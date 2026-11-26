defmodule Cinema.Import.Release do
  @moduledoc """
  What's in a release (a top-level file or folder in an inbox): its files,
  a fingerprint that changes while anything is still being copied, and what
  each file is.
  """
  alias Cinema.Parse

  @sample_max_bytes 300 * 1024 * 1024
  @in_progress ~r/\.(part|crdownload|!qb|tmp|partial|download)$/i

  @doc """
  Every regular file in the release at `path` (a file or a folder), with its
  path relative to the inbox, size and mtime.
  """
  def files(path, inbox) do
    path
    |> walk()
    |> Enum.map(fn file ->
      stat = File.stat!(file, time: :posix)
      %{abs: file, rel: Path.relative_to(file, inbox), size: stat.size, mtime: stat.mtime}
    end)
    |> Enum.sort_by(& &1.rel)
  end

  defp walk(path) do
    case File.lstat(path) do
      {:ok, %{type: :regular}} ->
        [path]

      {:ok, %{type: :directory}} ->
        path |> File.ls!() |> Enum.sort() |> Enum.flat_map(&walk(Path.join(path, &1)))

      _ ->
        []
    end
  end

  @doc "Changes whenever a file is added, removed, grows or is touched."
  def fingerprint(files) do
    files
    |> Enum.map(&"#{&1.rel}\0#{&1.size}\0#{&1.mtime}")
    |> Enum.join("\n")
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "Whether a download or copy is visibly still going on."
  def in_progress?(files), do: Enum.any?(files, &Regex.match?(@in_progress, &1.rel))

  @doc """
  Sorts files into main videos, extras, subtitles and leftovers. Each video
  gets the guess its path makes (`Cinema.Parse`).
  """
  def classify(files) do
    files
    |> Enum.map(&classify_one/1)
    |> Enum.group_by(& &1.type)
    |> then(&Map.merge(%{video: [], extra: [], subtitle: [], leftover: []}, &1))
  end

  defp classify_one(file) do
    name = Path.basename(file.rel)

    cond do
      Parse.video?(name) ->
        guess = Parse.guess(Path.split(file.rel))
        kind = guess.extra_kind || if(sample?(name, file.size), do: "sample")

        if kind,
          do: Map.merge(file, %{type: :extra, extra_kind: kind, guess: guess}),
          else: Map.merge(file, %{type: :video, guess: guess})

      Parse.subtitle?(name) ->
        Map.put(file, :type, :subtitle)

      true ->
        Map.put(file, :type, :leftover)
    end
  end

  defp sample?(name, size),
    do:
      size < @sample_max_bytes and
        Regex.match?(~r/(^|[\s._-])sample([\s._-]|$)/i, Path.rootname(name))

  @doc """
  The video each subtitle belongs to: one whose name it starts with, or
  whose episode code it has; otherwise, the only video of the release.
  Returns `{paired, unpaired}`, paired as `{subtitle, video, language info}`.
  """
  def pair_subtitles(subtitles, videos) do
    Enum.reduce(subtitles, {[], []}, fn sub, {paired, unpaired} ->
      case owner(sub, videos) do
        nil -> {paired, [sub | unpaired]}
        {video, rest} -> {[{sub, video, subtitle_info(rest)} | paired], unpaired}
      end
    end)
    |> then(fn {p, u} -> {Enum.reverse(p), Enum.reverse(u)} end)
  end

  defp owner(sub, videos) do
    sub_stem = sub.rel |> Path.basename() |> Path.rootname()

    by_name =
      Enum.find_value(videos, fn v ->
        stem = v.rel |> Path.basename() |> Path.rootname()
        if String.starts_with?(sub_stem, stem), do: {v, String.replace_prefix(sub_stem, stem, "")}
      end)

    by_code =
      Enum.find_value(videos, fn v ->
        code = episode_code(v.guess)
        if code && String.contains?(String.downcase(sub_stem), code), do: {v, sub_stem}
      end)

    by_name || by_code || only(videos, sub_stem)
  end

  defp only([video], rest), do: {video, rest}
  defp only(_, _), do: nil

  defp episode_code(%{season: s, episodes: [e | _]}) when is_integer(s),
    do: "s#{Cinema.Naming.pad(s)}e#{Cinema.Naming.pad(e)}"

  defp episode_code(_), do: nil

  @doc "Language and flags from what follows the video's name: `.en.forced`, `2_English`, `.eng.sdh`."
  def subtitle_info(rest) do
    tokens = rest |> String.downcase() |> String.split(~r/[^\p{L}\p{N}-]+/u, trim: true)

    # "hi" is Hindi on its own, but "hearing impaired" after another language.
    other_language = Enum.find_value(tokens -- ["hi"], &Cinema.Languages.code/1)

    %{
      language: other_language || if("hi" in tokens, do: "hi"),
      forced: "forced" in tokens or "foreign" in tokens,
      sdh:
        Enum.any?(tokens, &(&1 in ~w(sdh cc hearing))) or
          ("hi" in tokens and other_language != nil)
    }
  end
end
