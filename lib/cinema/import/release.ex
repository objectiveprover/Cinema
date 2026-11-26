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
  The video each subtitle belongs to. `targets` are the release's videos
  and extras (each with `:rel`, `:guess` and `:main?`); `chosen` maps a
  subtitle's path to the target path picked by hand.

  A subtitle goes with, in order: the target picked by hand; the target
  whose name it starts with (the longest such name); the target named like
  its folder (`Subs/<video>/2_English.srt`); the only target with the same
  season and episode; the only main video. Anything else is ambiguous and
  comes back with every target as a suggestion, best first, so the user can
  pick one. Nothing is ever left out.

  Returns `{paired, ambiguous}`: paired as `{subtitle, target, language
  info}`, ambiguous as `{subtitle, suggestions}`.
  """
  def pair_subtitles(subtitles, targets, chosen \\ %{}) do
    subtitles
    |> Enum.map(fn sub ->
      case owner(sub, targets, chosen) do
        {target, rest} -> {:paired, {sub, target, subtitle_info(rest)}}
        nil -> {:ambiguous, {sub, suggestions(sub, targets)}}
      end
    end)
    |> Enum.split_with(&match?({:paired, _}, &1))
    |> then(fn {p, a} -> {Enum.map(p, &elem(&1, 1)), Enum.map(a, &elem(&1, 1))} end)
  end

  defp owner(sub, targets, chosen) do
    sub_stem = stem(sub.rel)

    Enum.find_value([:chosen, :name, :folder, :episode, :only], fn rule ->
      rule(rule, sub, sub_stem, targets, chosen)
    end)
  end

  defp rule(:chosen, sub, sub_stem, targets, chosen) do
    with rel when is_binary(rel) <- chosen[sub.rel],
         %{} = target <- Enum.find(targets, &(&1.rel == rel)),
         do: {target, rest_after(sub_stem, stem(target.rel))}
  end

  defp rule(:name, _sub, sub_stem, targets, _chosen) do
    targets
    |> Enum.filter(&String.starts_with?(String.downcase(sub_stem), String.downcase(stem(&1.rel))))
    |> Enum.max_by(&String.length(stem(&1.rel)), fn -> nil end)
    |> case do
      nil -> nil
      target -> {target, rest_after(sub_stem, stem(target.rel))}
    end
  end

  defp rule(:folder, sub, sub_stem, targets, _chosen) do
    folder = sub.rel |> Path.dirname() |> Path.basename() |> String.downcase()

    case Enum.filter(targets, &(String.downcase(stem(&1.rel)) == folder)) do
      [target] -> {target, sub_stem}
      _ -> nil
    end
  end

  defp rule(:episode, sub, sub_stem, targets, _chosen) do
    case Enum.filter(targets, &same_episode?(sub_guess(sub), &1.guess)) do
      [target] -> {target, sub_stem}
      _ -> nil
    end
  end

  defp rule(:only, _sub, sub_stem, targets, _chosen) do
    case Enum.filter(targets, & &1.main?) do
      [target] -> {target, sub_stem}
      _ -> nil
    end
  end

  # What follows the video's name in the subtitle's (`.en.forced`), or the
  # whole name when it isn't named after the video.
  defp rest_after(sub_stem, target_stem) do
    if String.starts_with?(String.downcase(sub_stem), String.downcase(target_stem)),
      do: String.slice(sub_stem, String.length(target_stem)..-1//1),
      else: sub_stem
  end

  defp stem(rel), do: rel |> Path.basename() |> Path.rootname()

  defp sub_guess(sub), do: Parse.guess(Path.split(sub.rel))

  defp same_episode?(%{season: s, episodes: [_ | _] = a}, %{season: s, episodes: [_ | _] = b})
       when is_integer(s),
       do: not MapSet.disjoint?(MapSet.new(a), MapSet.new(b))

  defp same_episode?(_, _), do: false

  @doc """
  Every target ranked for a subtitle, with the reason it's suggested:
  `[%{target: t, reason: text | nil}]`.
  """
  def suggestions(sub, targets) do
    guess = sub_guess(sub)
    sub_stem = String.downcase(stem(sub.rel))
    folder = sub.rel |> Path.dirname() |> Path.basename() |> String.downcase()

    targets
    |> Enum.map(fn t ->
      t_stem = String.downcase(stem(t.rel))
      prefix = common_prefix(sub_stem, t_stem)

      signals = [
        {same_episode?(guess, t.guess), 1000, "Same episode"},
        {folder == t_stem, 800, "In a folder named after it"},
        {prefix >= 4, 10 * prefix, "Similar name"},
        {same_season?(guess, t.guess), 100, "Same season"},
        {Path.dirname(sub.rel) == Path.dirname(t.rel), 50, "Same folder"},
        {t.main?, 1, nil}
      ]

      hits = Enum.filter(signals, &elem(&1, 0))
      score = hits |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      reason = Enum.find_value(hits, &elem(&1, 2))
      {score, %{target: t, reason: reason}}
    end)
    |> Enum.sort_by(fn {score, s} -> {-score, s.target.rel} end)
    |> Enum.map(&elem(&1, 1))
  end

  defp same_season?(%{season: s}, %{season: s}) when is_integer(s), do: true
  defp same_season?(_, _), do: false

  defp common_prefix(a, b) do
    Enum.zip(String.graphemes(a), String.graphemes(b))
    |> Enum.take_while(fn {x, y} -> x == y end)
    |> length()
  end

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
