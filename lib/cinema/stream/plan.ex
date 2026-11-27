defmodule Cinema.Stream.Plan do
  @moduledoc """
  How a file plays in Safari, decided before anything runs (pure): which
  streams are copied and which are transcoded, where segments begin, and the
  HLS playlists that follow from that.

  * Video: H.264 (8-bit) and HEVC (8/10-bit, SDR, HDR10, HLG) are copied;
    everything else becomes H.264. Copied video can only be cut at its own
    keyframes, so segments start at the keyframes found near each 6 s mark;
    transcoded video gets keyframes forced on an exact 6 s grid.
    Copied HDR (HDR10, HLG) also gets an SDR alternative: the same
    segments transcoded to H.264 with the HDR tone-mapped, for screens that
    can't show HDR video. Interlaced video is deinterlaced when transcoded.
    Dolby Vision with a compatible base layer (profiles 7, 8…) is copied
    without its Dolby Vision layers, so it plays as that base layer (HDR10,
    HLG or SDR); profile 5, which has none, is transcoded.
  * Audio: AAC, AC-3 and E-AC-3 are copied, the rest becomes AAC. Every
    audio track is an HLS rendition cut at the video's boundaries, so the
    player's audio menu can switch between them.
  * Text subtitles are WebVTT renditions, each one file for the whole video.

  Playback lasts as long as the video: audio that runs on past it is cut
  there. Every stream is written with a fixed offset added to its timestamps
  (`offset/0`), so no timestamp is negative and every run of ffmpeg, from
  wherever it starts, produces the same timeline. WebVTT is mapped onto it
  with `X-TIMESTAMP-MAP`.
  """

  @segment 6.0
  @offset 10
  @copy_audio ~w(aac ac3 eac3)

  defstruct [:duration, :boundaries, :video, :sdr, :audio, :subtitles, :bandwidth]

  def offset, do: @offset
  def segment_length, do: @segment

  @doc """
  The plan for a probed file. `opts`: `:keyframes` (for copied video),
  `:encoder`, `:audio_languages`, `:subtitles` (tracks from
  `Cinema.Subtitles`), `:subtitle_default` (a track id or nil).
  """
  def build(%{"streams" => streams} = probe, size, opts) do
    video =
      streams
      |> Enum.find(
        &(&1["codec_type"] == "video" and get_in(&1, ["disposition", "attached_pic"]) != 1)
      )

    # The video's own length (files imported before the probe recorded it
    # have the container's, which can run on past the picture).
    duration = (video && Cinema.Probe.stream_duration(video)) || probe["duration"] || 0.0

    encoder = opts[:encoder] || :software
    video_plan = video && video_plan(video, encoder)

    boundaries =
      case video_plan do
        %{mode: :copy} -> keyframe_boundaries(opts[:keyframes] || [], duration)
        _ -> grid_boundaries(duration)
      end

    audio =
      streams
      |> Enum.filter(&(&1["codec_type"] == "audio"))
      |> Enum.map(&audio_plan/1)
      |> mark_default(opts[:audio_languages] || [])
      |> unique_names()

    %__MODULE__{
      duration: duration,
      boundaries: boundaries,
      video: video_plan,
      sdr: video && sdr_plan(video_plan, video, encoder),
      audio: audio,
      subtitles: mark_subtitle_default(opts[:subtitles] || [], opts[:subtitle_default]),
      bandwidth: bandwidth(video_plan, size, duration)
    }
  end

  # ---- Video ---------------------------------------------------------------------

  defp video_plan(s, encoder) do
    codec = s["codec_name"]
    pix_fmt = s["pix_fmt"]
    dolby_vision = dolby_vision_profile(s)

    copy? =
      (codec == "h264" and pix_fmt in ~w(yuv420p yuvj420p)) or
        (codec == "hevc" and pix_fmt in ~w(yuv420p yuv420p10le) and dolby_vision != 5)

    if copy? do
      %{
        index: s["index"],
        width: s["width"],
        height: s["height"],
        mode: :copy,
        codec: codec,
        codecs: codec_string(codec, s["profile"], s["level"]),
        range: range(s["color_transfer"]),
        dolby_vision: dolby_vision
      }
    else
      transcode_plan(s, encoder)
    end
  end

  # H.264, SDR, at most 1080p: for video Safari can't play as it is, and as
  # the SDR alternative to copied HDR.
  defp transcode_plan(s, encoder) do
    {w, h} = scaled(s["width"], s["height"])

    %{
      index: s["index"],
      mode: :transcode,
      encoder: encoder,
      hdr: s["color_transfer"] in ["smpte2084", "arib-std-b67"],
      deinterlace: s["field_order"] in ~w(tt bb tb bt),
      codec: "h264",
      codecs: "avc1.640029",
      range: "SDR",
      width: w,
      height: h
    }
  end

  # Safari drops an HDR variant when the screen can't show HDR video (a
  # MacBook Air's), so copied HDR comes with an SDR transcode too.
  defp sdr_plan(%{mode: :copy, range: range}, s, encoder) when range != "SDR",
    do: transcode_plan(s, encoder)

  defp sdr_plan(_video_plan, _s, _encoder), do: nil

  defp dolby_vision_profile(s) do
    (s["side_data_list"] || [])
    |> Enum.find_value(
      &((is_binary(&1["side_data_type"]) and &1["side_data_type"] =~ "DOVI") && &1["dv_profile"])
    )
  end

  defp scaled(w, h) when is_integer(w) and is_integer(h) and h > 1080,
    do: {round(w * 1080 / h / 2) * 2, 1080}

  defp scaled(w, h), do: {w, h}

  defp range("smpte2084"), do: "PQ"
  defp range("arib-std-b67"), do: "HLG"
  defp range(_), do: "SDR"

  @doc "The RFC 6381 codec string Safari needs to pick the stream."
  def codec_string("h264", profile, level) do
    prefix =
      case profile do
        p when p in ["Baseline", "Constrained Baseline"] -> "42E0"
        "Main" -> "4D40"
        "High 10" -> "6E00"
        _ -> "6400"
      end

    "avc1." <> prefix <> hex(level || 41)
  end

  def codec_string("hevc", profile, level) do
    base = if profile == "Main 10", do: "hvc1.2.4", else: "hvc1.1.6"
    "#{base}.L#{level || 120}.B0"
  end

  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(2, "0")

  defp bandwidth(%{mode: :copy}, size, duration) when is_number(size) and duration > 0,
    do: round(size * 8 / duration * 1.5)

  defp bandwidth(_, _, _), do: 15_000_000

  # ---- Segments ---------------------------------------------------------------------

  @doc """
  Segment starts at the keyframes: the first is always 0, and a keyframe
  closer than 1 s to the previous start or to the end starts nothing.
  """
  def keyframe_boundaries([], duration), do: grid_boundaries(duration)

  def keyframe_boundaries(keyframes, duration) do
    keyframes
    |> Enum.sort()
    |> Enum.reduce([0.0], fn t, [last | _] = acc ->
      if t - last >= 1.0 and duration - t >= 1.0, do: [t | acc], else: acc
    end)
    |> Enum.reverse()
  end

  @doc "Segment starts every 6 s (the last segment is at least 1 s long)."
  def grid_boundaries(duration) do
    0
    |> Stream.iterate(&(&1 + 1))
    |> Stream.map(&(&1 * @segment))
    |> Enum.take_while(&(&1 == 0 or duration - &1 >= 1.0))
  end

  @doc "`[{index, start, length}]` for every segment."
  def segments(%__MODULE__{boundaries: b, duration: d}) do
    ends = tl(b) ++ [d]
    b |> Enum.zip(ends) |> Enum.with_index(fn {s, e}, i -> {i, s, max(e - s, 0.001)} end)
  end

  def segment_count(%__MODULE__{boundaries: b}), do: length(b)

  @doc """
  The segment a fragment starting at `time` (in plan time) belongs to.
  Fragment times are decode times, which run a little ahead of the
  presentation times the boundaries are, hence the tolerance.
  """
  def segment_at(%__MODULE__{boundaries: b}, time, tolerance) do
    b |> Enum.take_while(&(&1 <= time + tolerance)) |> length() |> Kernel.-(1) |> max(0)
  end

  # ---- Audio ------------------------------------------------------------------------

  defp audio_plan(s) do
    tags = s["tags"] || %{}
    language = Cinema.Languages.code(tags["language"])
    channels = s["channels"] || 2
    copy? = s["codec_name"] in @copy_audio

    %{
      index: s["index"],
      mode: if(copy?, do: :copy, else: :transcode),
      codecs: audio_codec(if(copy?, do: s["codec_name"], else: "aac")),
      channels: if(copy?, do: channels, else: min(channels, 6)),
      language: language,
      name: audio_name(language, tags["title"], channels),
      file_default: get_in(s, ["disposition", "default"]) == 1
    }
  end

  defp audio_codec("aac"), do: "mp4a.40.2"
  defp audio_codec("ac3"), do: "ac-3"
  defp audio_codec("eac3"), do: "ec-3"

  defp audio_name(language, title, channels) do
    name = if language, do: Cinema.Languages.name(language), else: "Audio"
    layout = %{1 => "Mono", 2 => "Stereo", 6 => "5.1", 8 => "7.1"}[channels]

    cond do
      is_binary(title) and title != "" and
          not String.contains?(String.downcase(title), String.downcase(name)) ->
        "#{name} (#{title})"

      layout ->
        "#{name} #{layout}"

      true ->
        name
    end
  end

  # The first track in a preferred language, else the one flagged default,
  # else the first.
  defp mark_default([], _prefs), do: []

  defp mark_default(tracks, prefs) do
    chosen =
      Enum.find_value(prefs, fn lang -> Enum.find(tracks, &(&1.language == lang)) end) ||
        Enum.find(tracks, & &1.file_default) || hd(tracks)

    Enum.map(tracks, &Map.put(&1, :default, &1.index == chosen.index))
  end

  defp unique_names(tracks) do
    tracks
    |> Enum.map_reduce(%{}, fn t, seen ->
      n = Map.get(seen, t.name, 0) + 1
      {if(n > 1, do: %{t | name: "#{t.name} #{n}"}, else: t), Map.put(seen, t.name, n)}
    end)
    |> elem(0)
  end

  defp mark_subtitle_default(tracks, default),
    do: Enum.map(tracks, &Map.put(&1, :default, &1.id == default))

  # ---- Playlists -------------------------------------------------------------------

  @doc """
  The master playlist: the video variant (and its SDR alternative, for
  copied HDR), the audio and subtitle renditions they share.
  """
  def master(%__MODULE__{} = plan) do
    audio =
      for a <- plan.audio do
        ~s(#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="#{escape(a.name)}") <>
          lang(a.language) <>
          ~s(,AUTOSELECT=YES,DEFAULT=#{yes(a.default)},CHANNELS="#{a.channels}",URI="a/#{a.index}/index.m3u8")
      end

    subs =
      for s <- plan.subtitles do
        ~s(#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="#{escape(s.name)}") <>
          lang(s.language) <>
          ~s(,AUTOSELECT=YES,DEFAULT=#{yes(s.default)},FORCED=#{yes(s.forced)},URI="s/#{s.id}/index.m3u8")
      end

    # HDR first: a player that can show it starts there; one that can't
    # skips it for the SDR transcode.
    variants =
      [{plan.video, plan.bandwidth, "v/index.m3u8"}] ++
        if(plan.sdr, do: [{plan.sdr, bandwidth(plan.sdr, nil, nil), "sdr/index.m3u8"}], else: [])

    lines(
      ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"] ++
        audio ++ subs ++ Enum.flat_map(variants, &variant(plan, &1))
    )
  end

  defp variant(plan, {video, bandwidth, uri}) do
    codecs =
      [video && video.codecs | Enum.map(plan.audio, & &1.codecs)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    [
      "#EXT-X-STREAM-INF:BANDWIDTH=#{bandwidth},CODECS=\"#{Enum.join(codecs, ",")}\"" <>
        resolution(video) <>
        if(video, do: ",VIDEO-RANGE=#{video.range}", else: "") <>
        if(plan.audio != [], do: ~s(,AUDIO="audio"), else: "") <>
        if(plan.subtitles != [], do: ~s(,SUBTITLES="subs"), else: ""),
      uri
    ]
  end

  defp resolution(%{width: w, height: h}) when is_integer(w) and is_integer(h),
    do: ",RESOLUTION=#{w}x#{h}"

  defp resolution(_), do: ""

  defp lang(nil), do: ""
  defp lang(code), do: ~s(,LANGUAGE="#{code}")

  defp yes(true), do: "YES"
  defp yes(_), do: "NO"

  defp escape(text), do: String.replace(text, "\"", "'")

  @doc "A media playlist (video or one audio rendition), every segment listed."
  def media_playlist(%__MODULE__{} = plan) do
    segments = segments(plan)

    target =
      segments
      |> Enum.map(fn {_, _, len} -> len end)
      |> Enum.max(fn -> @segment end)
      |> Float.ceil()
      |> trunc()

    lines(
      [
        "#EXTM3U",
        "#EXT-X-VERSION:7",
        "#EXT-X-TARGETDURATION:#{target}",
        "#EXT-X-PLAYLIST-TYPE:VOD",
        "#EXT-X-MEDIA-SEQUENCE:0",
        "#EXT-X-INDEPENDENT-SEGMENTS",
        ~s(#EXT-X-MAP:URI="init.mp4")
      ] ++
        Enum.flat_map(segments, fn {i, _, len} -> ["#EXTINF:#{seconds(len)},", "#{i}.m4s"] end) ++
        ["#EXT-X-ENDLIST"]
    )
  end

  @doc "A subtitle playlist: one WebVTT file covering the whole video."
  def subtitle_playlist(%__MODULE__{duration: d}) do
    lines([
      "#EXTM3U",
      "#EXT-X-VERSION:7",
      "#EXT-X-TARGETDURATION:#{trunc(Float.ceil(d * 1.0))}",
      "#EXT-X-PLAYLIST-TYPE:VOD",
      "#EXT-X-MEDIA-SEQUENCE:0",
      "#EXTINF:#{seconds(d)},",
      "subtitles.vtt",
      "#EXT-X-ENDLIST"
    ])
  end

  @doc "WebVTT mapped onto the video's timeline (which starts at `offset/0`)."
  def timestamp_map(vtt) do
    header = "X-TIMESTAMP-MAP=MPEGTS:#{@offset * 90_000},LOCAL:00:00:00.000"

    case String.split(vtt, "\n", parts: 2) do
      ["WEBVTT" <> _ = first, rest] -> first <> "\n" <> header <> "\n" <> rest
      _ -> "WEBVTT\n" <> header <> "\n\n" <> vtt
    end
  end

  defp seconds(s), do: :erlang.float_to_binary(s * 1.0, decimals: 3)
  defp lines(list), do: Enum.join(list, "\n") <> "\n"
end
