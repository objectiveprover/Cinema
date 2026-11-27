defmodule Cinema.Subtitles do
  @moduledoc """
  A video's text subtitles, from files next to it and from tracks inside it,
  as WebVTT. Converted tracks are kept in `metadata/subtitles/<file id>/`;
  tracks inside a video are extracted in one pass after import (reading the
  whole file), or when first played if that hasn't happened yet.

  Image subtitles (Blu-ray PGS, DVD VobSub) can't become text and are left
  out.
  """
  require Logger
  alias Cinema.{Languages, Libraries, Paths, Repo, Settings}
  alias Cinema.Catalog.MediaFile

  @text_codecs ~w(subrip srt ass ssa webvtt mov_text text)

  @doc """
  The text tracks of a file: `%{id, language, name, forced, sdh, source}`.
  Ids are `f<n>` for files next to the video and `e<stream index>` for
  tracks in it; `source` is where a file came from (`"release"`,
  `"opensubtitles"`…), or `"embedded"`.

  Tracks in the video come first, then the files next to it in the order
  they were added, so a new file only ever adds a name: the names of a
  stream already playing still point at the same tracks.
  """
  def tracks(%MediaFile{} = file) do
    # Read again: a file loaded earlier doesn't know of one just added.
    file = Repo.preload(file, :subtitles, force: true)

    sidecars =
      for s <- Enum.sort_by(file.subtitles, & &1.id) do
        %{
          id: "f#{s.id}",
          language: s.language,
          forced: s.forced,
          sdh: s.sdh,
          source: s.source,
          name: name(s.language, s.forced, s.sdh, nil)
        }
      end

    embedded =
      for t <- (file.probe || %{})["subtitles"] || [], t["codec"] in @text_codecs do
        language = Languages.code(t["language"])
        forced = t["forced"] == true or forced_title?(t["title"])
        sdh = t["hearing_impaired"] == true or sdh_title?(t["title"])

        %{
          id: "e#{t["index"]}",
          language: language,
          forced: forced,
          sdh: sdh,
          source: "embedded",
          name: name(language, forced, sdh, t["title"])
        }
      end

    unique_names(embedded ++ sidecars)
  end

  defp forced_title?(title), do: is_binary(title) and String.downcase(title) =~ "forced"

  defp sdh_title?(title),
    do: is_binary(title) and String.downcase(title) =~ ~r/sdh|hearing|\bcc\b/

  defp name(language, forced, sdh, title) do
    base = if language, do: Languages.name(language), else: "Subtitles"

    note =
      cond do
        forced -> " (forced)"
        sdh -> " (SDH)"
        true -> ""
      end

    extra =
      if is_binary(title) and title != "" and
           not String.contains?(String.downcase(title), String.downcase(base)) and not forced and
           not sdh,
         do: " – #{title}",
         else: ""

    base <> note <> extra
  end

  defp unique_names(tracks) do
    tracks
    |> Enum.map_reduce(%{}, fn t, seen ->
      n = Map.get(seen, t.name, 0) + 1
      {if(n > 1, do: %{t | name: "#{t.name} #{n}"}, else: t), Map.put(seen, t.name, n)}
    end)
    |> elem(0)
  end

  @doc """
  The track shown when playback starts: in the first preferred language that
  has one, a full track, else SDH, else forced. Nil when no preferred
  language has subtitles (or none are preferred). Files next to the video
  come before tracks in it.
  """
  def default(tracks, languages \\ Settings.get(:subtitle_languages)) do
    Enum.find_value(languages, fn lang ->
      in_lang =
        tracks
        |> Enum.filter(&(&1.language == lang))
        |> Enum.sort_by(&String.starts_with?(&1.id, "e"))

      (Enum.find(in_lang, &(not &1.forced and not &1.sdh)) || Enum.find(in_lang, & &1.sdh) ||
         List.first(in_lang))
      |> case do
        nil -> nil
        track -> track.id
      end
    end)
  end

  @doc "The WebVTT of a track, converting it the first time."
  def vtt(%MediaFile{} = file, "f" <> id) do
    file = Repo.preload(file, [:library, :subtitles])

    case Enum.find(file.subtitles, &(to_string(&1.id) == id)) do
      nil ->
        {:error, :not_found}

      sub ->
        cached(file, "f" <> id, fn out ->
          convert_sidecar(Path.join(Libraries.dir(file.library), sub.path), out)
        end)
    end
  end

  def vtt(%MediaFile{} = file, "e" <> index) do
    case Integer.parse(index) do
      {i, ""} -> cached(file, "e#{i}", fn _out -> extract(file, [i]) end)
      _ -> {:error, :not_found}
    end
  end

  def vtt(_, _), do: {:error, :not_found}

  defp cached(file, id, make) do
    path = Path.join(dir(file), "#{id}.vtt")

    if File.exists?(path) do
      File.read(path)
    else
      with :ok <- File.mkdir_p(dir(file)), :ok <- make.(path), do: File.read(path)
    end
  end

  defp dir(file), do: Path.join(Paths.subtitles_dir(), to_string(file.id))

  @doc """
  Extracts the text tracks inside a file (all of them by default) in one
  pass over it.
  """
  def extract(%MediaFile{} = file, indexes \\ nil) do
    file = Repo.preload(file, :library)
    indexes = indexes || for(t <- tracks(file), "e" <> i <- [t.id], do: String.to_integer(i))
    todo = Enum.reject(indexes, &File.exists?(Path.join(dir(file), "e#{&1}.vtt")))

    if todo == [] do
      :ok
    else
      File.mkdir_p!(dir(file))
      video = Path.join(Libraries.dir(file.library), file.path)
      outputs = Enum.flat_map(todo, &["-map", "0:#{&1}", "-f", "webvtt", tmp(file, &1)])

      case ffmpeg(~w(-nostdin -v error -i) ++ [video] ++ outputs, 600_000) do
        :ok -> Enum.each(todo, &File.rename!(tmp(file, &1), Path.join(dir(file), "e#{&1}.vtt")))
        error -> error
      end
    end
  end

  defp tmp(file, index), do: Path.join(dir(file), "e#{index}.vtt.part")

  # Files that aren't UTF-8 are almost always Windows-1252.
  defp convert_sidecar(source, out) do
    charset =
      if source |> File.read!() |> String.valid?(), do: [], else: ["-sub_charenc", "CP1252"]

    with :ok <-
           ffmpeg(
             ~w(-nostdin -v error) ++ charset ++ ["-i", source, "-f", "webvtt", out <> ".part"],
             60_000
           ) do
      File.rename(out <> ".part", out)
    end
  end

  defp ffmpeg(args, timeout) do
    case Cinema.Cmd.run(Settings.get(:ffmpeg_path), args,
           stderr_to_stdout: true,
           timeout: timeout
         ) do
      {_, 0} ->
        :ok

      {output, status} ->
        Logger.warning(
          "subtitle conversion failed (#{inspect(status)}): #{String.slice(output, 0, 300)}"
        )

        {:error, :conversion_failed}
    end
  end

  @doc "Forgets the converted subtitles of a file (when its subtitles change)."
  def clear(%MediaFile{} = file), do: File.rm_rf(dir(file))
end

defmodule Cinema.Subtitles.Extract do
  @moduledoc "Extracts a file's embedded text subtitles after it's imported."
  use Oban.Worker, queue: :metadata, priority: 2, max_attempts: 2

  @impl true
  def perform(%Oban.Job{args: %{"file_id" => id}}) do
    case Cinema.Repo.get(Cinema.Catalog.MediaFile, id) do
      nil -> :ok
      file -> Cinema.Subtitles.extract(file)
    end
  end
end
