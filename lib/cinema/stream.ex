defmodule Cinema.Stream do
  @moduledoc """
  HLS playback for Safari. A playback is a session (`Cinema.Stream.Session`)
  named by an id the player page makes up; its URLs carry the file id too,
  so a session that stopped while the player was paused is simply started
  again on the next request.

      /stream/<file>/<session>/master.m3u8
      /stream/<file>/<session>/v/index.m3u8, v/init.mp4, v/<n>.m4s
      /stream/<file>/<session>/sdr/…                  (SDR alternative to HDR)
      /stream/<file>/<session>/a/<track>/…            (audio renditions)
      /stream/<file>/<session>/s/<track>/index.m3u8   (subtitles)
  """
  import Ecto.Query
  alias Cinema.{Libraries, Probe, Repo, Settings, Subtitles}
  alias Cinema.Catalog.MediaFile
  alias Cinema.Stream.{Keyframes, Plan, Session}

  @wait 60_000

  @doc "Starts the stream registry and the session supervisor."
  def child_specs do
    File.rm_rf(Path.join(Cinema.Paths.cache_dir(), "hls"))

    [
      {Registry, keys: :unique, name: Cinema.Stream.Registry},
      {DynamicSupervisor, name: Cinema.Stream.Sessions, strategy: :one_for_one}
    ]
  end

  @doc "A new session id for a player."
  def new_id, do: :crypto.strong_rand_bytes(12) |> Base.url_encode64(padding: false)

  @doc "The session `id` playing file `file_id`, started if needed."
  def session(id, file_id) do
    with true <- Regex.match?(~r/^[A-Za-z0-9_-]{8,64}$/, id) || {:error, :bad_session},
         %MediaFile{} = file <- Repo.get(MediaFile, file_id) || {:error, :not_found} do
      case Registry.lookup(Cinema.Stream.Registry, id) do
        [{pid, _}] -> {:ok, pid}
        [] -> start(id, file)
      end
    end
  end

  defp start(id, file) do
    make_room()

    case DynamicSupervisor.start_child(Cinema.Stream.Sessions, {Session, {id, file}}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  # At most `max_sessions` play at once: the one idle longest makes way.
  defp make_room do
    sessions =
      Registry.select(Cinema.Stream.Registry, [{{:"$1", :"$2", :"$3"}, [], [{{:"$2", :"$3"}}]}])

    if length(sessions) >= Settings.get(:max_sessions) do
      {pid, _} = Enum.min_by(sessions, &elem(&1, 1))
      DynamicSupervisor.terminate_child(Cinema.Stream.Sessions, pid)
    end
  end

  def plan(pid), do: GenServer.call(pid, :plan, @wait)
  def init_segment(pid, key), do: GenServer.call(pid, {:init, key}, @wait)
  def segment(pid, key, n), do: GenServer.call(pid, {:segment, key, n}, @wait)

  @doc """
  The plan for a file and the absolute path of its video. Keyframes for
  copied video are found the first time and stored with the file.
  """
  def plan_for(%MediaFile{} = file) do
    file = Repo.preload(file, [:library, :subtitles])
    source = Path.join(Libraries.dir(file.library), file.path)

    with true <- File.exists?(source) || {:error, :missing},
         {:ok, probe} <- probe(file, source) do
      tracks = Subtitles.tracks(%{file | probe: probe})

      base_opts = [
        encoder: :software,
        audio_languages: Settings.get(:audio_languages),
        subtitles: tracks,
        subtitle_default: Subtitles.default(tracks)
      ]

      draft = Plan.build(probe, file.size, base_opts)

      keyframes =
        case draft.video do
          %{mode: :copy, index: index} ->
            [keyframes: keyframes(file, source, index, draft.duration)]

          _ ->
            []
        end

      encoder =
        if match?(%{mode: :transcode}, draft.video) or draft.sdr != nil,
          do: [encoder: Cinema.Stream.Encoder.current()],
          else: []

      opts = base_opts |> Keyword.merge(keyframes) |> Keyword.merge(encoder)

      {:ok, Plan.build(probe, file.size, opts), source}
    end
  end

  # Files imported before the probe kept its streams are probed again.
  defp probe(%{probe: %{"streams" => [_ | _]} = probe}, _source), do: {:ok, probe}

  defp probe(file, source) do
    with {:ok, summary} <- Probe.run(source) do
      stored = summary |> Map.delete(:raw) |> Map.put(:streams, summary.raw["streams"])
      Repo.update!(Ecto.Changeset.change(file, probe: stored))
      {:ok, JSON.decode!(JSON.encode!(stored))}
    end
  end

  defp keyframes(%{keyframes: [_ | _] = stored}, _source, _index, _duration), do: stored

  defp keyframes(file, source, index, duration) do
    case Keyframes.scan(source, index, duration) do
      {:ok, times} ->
        Repo.update_all(from(f in MediaFile, where: f.id == ^file.id), set: [keyframes: times])
        times

      {:error, _} ->
        []
    end
  end

  @doc """
  The ffmpeg arguments for one rendition, starting at segment `n` (pure,
  apart from asking `encoder` for the transcoder's arguments).
  """
  def ffmpeg_args(%Plan{} = plan, key, stream, source, n, encoder) do
    start = Enum.at(plan.boundaries, n)
    common_in = ~w(-nostdin -hide_banner -loglevel error)

    {pre, seek, codec} =
      case {key, stream} do
        # Copied video can only start at a keyframe: begin a little before
        # the segment and let the session drop what comes first.
        {:video, %{mode: :copy} = v} ->
          seek = if n == 0, do: [], else: ["-ss", fmt(max(start - 3.0, 0.0))]
          tag = if v.codec == "hevc", do: ["-tag:v", "hvc1"], else: []

          # Safari won't play `hvc1` that still carries Dolby Vision NAL
          # units (62: the RPU metadata, 63: profile 7's enhancement layer);
          # without them it's the plain base layer the playlist announces.
          dovi =
            if v[:dolby_vision], do: ["-bsf:v", "filter_units=remove_types=62|63"], else: []

          {[], seek, ["-map", "0:#{v.index}", "-c:v", "copy"] ++ tag ++ dovi}

        # The video, or the SDR alternative to copied HDR.
        {video, %{mode: :transcode} = v} when video in [:video, :sdr] ->
          {pre, out} = encoder.video_args(v.encoder, v)
          keyframes = plan.boundaries |> Enum.drop(n) |> Enum.map_join(",", &fmt/1)
          {pre, seek(n, start), out ++ ["-force_key_frames", keyframes]}

        {{:audio, _}, %{mode: :copy} = a} ->
          {[], seek(n, start), ["-map", "0:#{a.index}", "-c:a", "copy"]}

        {{:audio, _}, %{mode: :transcode} = a} ->
          bitrate = if a.channels > 2, do: "384k", else: "192k"

          {[], seek(n, start),
           ["-map", "0:#{a.index}", "-c:a", "aac", "-ac", "#{a.channels}", "-b:a", bitrate]}
      end

    container =
      case key do
        video when video in [:video, :sdr] ->
          [
            "-movflags",
            "+frag_keyframe+empty_moov+default_base_moof+frag_discont",
            "-video_track_timescale",
            "90000"
          ]

        _ ->
          [
            "-movflags",
            "+empty_moov+delay_moov+default_base_moof+frag_discont",
            "-frag_duration",
            "200000"
          ]
      end

    common_in ++
      pre ++
      seek ++
      stop(plan.duration) ++
      ["-copyts", "-i", source] ++
      codec ++
      ~w(-sn -dn -map_metadata -1 -map_chapters -1 -avoid_negative_ts disabled -max_muxing_queue_size 4096) ++
      ["-output_ts_offset", "#{Plan.offset()}", "-f", "mp4"] ++ container ++ ["pipe:1"]
  end

  # Nothing past the end of the video: the last segment holds what the
  # playlist says it does.
  defp stop(duration) when duration > 0, do: ["-to", fmt(duration)]
  defp stop(_duration), do: []

  defp seek(0, _start), do: []
  defp seek(_n, start), do: ["-ss", fmt(start)]

  defp fmt(seconds), do: :erlang.float_to_binary(seconds * 1.0, decimals: 3)
end
