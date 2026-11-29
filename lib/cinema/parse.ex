defmodule Cinema.Parse do
  @moduledoc """
  Reads what a file's name and folders say about it (pure).

  Each path segment is read on its own: tags (`{tmdb-N}`, `[Group]`) are
  taken out, separators become spaces, and the title is whatever comes before
  the first *marker*: an episode code, a season, a year, or release noise
  (resolution, source, codec…). Then the file name and its folders are
  combined, nearest first: the file name says which episode it is, a folder
  may add the season, the show's title or the year. Folders that say nothing
  (`Disc 2`, `Complete Series`, `1080p`) are skipped, which is how unevenly
  nested releases end up read the same way as tidy ones.
  """

  defmodule Guess do
    @moduledoc "What a path says about a video."
    @derive JSON.Encoder
    defstruct title: nil,
              year: nil,
              tmdb_id: nil,
              season: nil,
              episodes: [],
              absolute: nil,
              part: nil,
              extra_kind: nil

    @type t :: %__MODULE__{}

    def episode?(%__MODULE__{episodes: eps, absolute: abs, season: season}),
      do: eps != [] or abs != nil or season != nil
  end

  @video_exts ~w(.mkv .mp4 .m4v .avi .mov .wmv .mpg .mpeg .ts .m2ts .webm .flv .ogm .divx .3gp .vob)
  @subtitle_exts ~w(.srt .ass .ssa .vtt .sub .idx .sup)

  def video?(name), do: String.downcase(Path.extname(name)) in @video_exts
  def subtitle?(name), do: String.downcase(Path.extname(name)) in @subtitle_exts

  @doc """
  The guess for a video, from its path inside the release (the release
  folder first, the file name last), e.g.
  `["Show.S01.1080p", "Disc 1", "Show.S01E02.mkv"]`.
  """
  @spec guess([String.t()]) :: Guess.t()
  def guess(segments) do
    [file | parents] = Enum.reverse(segments)
    combine(read(Path.rootname(file), :file), Enum.map(parents, &read(&1, :dir)))
  end

  @doc """
  The guess a title read on its own makes, as if it were a file name
  without an extension, e.g. the title inside a video file:
  `"Kojak - S01E02 - Close Cover"` names the show and the episode.
  """
  @spec guess_text(String.t()) :: Guess.t()
  def guess_text(text), do: combine(read(text, :file), [])

  @doc """
  A clean title for an extra from its file name: the name up to the release
  noise, without the title it belongs to (`title_name`) in front, e.g.
  `"The IT Crowd Extras 1 - Series 1 DVD-RIP x264.mkv"` →
  `"Extras 1 - Series 1"`. Falls back to the plain file name.

  The title inside the video (`embedded`) is used instead of the file name
  when, cleaned up the same way, it says more than the title's own name.
  """
  @spec extra_title(String.t(), String.t() | nil, String.t() | nil) :: String.t()
  def extra_title(file_name, title_name, embedded \\ nil) do
    stem = Path.rootname(Path.basename(file_name))
    inner = embedded && extra_name(embedded, title_name)

    cond do
      inner not in [nil, ""] and words(inner) != words(title_name) -> inner
      (name = extra_name(stem, title_name)) != "" -> name
      true -> stem
    end
  end

  defp words(nil), do: []

  defp words(text),
    do: ~r/[\p{L}\p{N}]+/u |> Regex.scan(String.downcase(text)) |> List.flatten()

  defp extra_name(text, title_name) do
    text
    |> named()
    |> drop_leading_title(title_name)
    |> String.replace(~r/^[\s\-_.]*(?:\(?(?:19|20)\d{2}\)?(?![\p{L}\p{N}]))?/u, "")
    |> String.trim()
    |> String.trim_trailing("-")
    |> String.trim()
  end

  @doc """
  What a file's name calls its video, up to the release noise and without
  tags, e.g. `"Movie - Kojak 1987 (The Price of Justice) 1080p.mp4"` →
  `"Movie - Kojak 1987 (The Price of Justice)"`. For a video without an
  episode number, this is the episode's name. Falls back to the plain
  file name.
  """
  @spec own_name(String.t()) :: String.t()
  def own_name(file_name), do: own_name_text(Path.rootname(Path.basename(file_name)))

  @doc """
  What a title read on its own calls its video, like `own_name/1` for text
  that isn't a file name (its dots stay: `"Mr. Robot"`).
  """
  @spec own_name_text(String.t()) :: String.t()
  def own_name_text(text) do
    case text |> named() |> String.trim() do
      "" -> text
      name -> name
    end
  end

  defp named(stem) do
    {_, untagged} = take_tmdb_tag(stem)
    text = untagged |> strip_tags() |> separators()

    cut =
      case noise_marker(text) do
        %{at: at} when at > 0 -> at
        _ -> String.length(text)
      end

    String.slice(text, 0, cut)
  end

  defp drop_leading_title(text, title) when title in [nil, ""], do: text

  defp drop_leading_title(text, title) do
    words = fn s -> Regex.scan(~r/[\p{L}\p{N}]+/u, s, return: :index) end
    lower = fn s, {start, len} -> s |> binary_part(start, len) |> String.downcase() end
    title_words = title |> words.() |> Enum.map(&lower.(title, hd(&1)))
    text_words = words.(text)

    prefix? =
      length(text_words) > length(title_words) and
        text_words |> Enum.take(length(title_words)) |> Enum.map(&lower.(text, hd(&1))) ==
          title_words

    if prefix? and title_words != [] do
      [{start, len}] = Enum.at(text_words, length(title_words) - 1)
      binary_part(text, start + len, byte_size(text) - start - len)
    else
      text
    end
  end

  # ---- One segment --------------------------------------------------------

  @extra_dirs %{
    "featurette" => "featurette",
    "featurettes" => "featurette",
    "behind the scenes" => "behind_the_scenes",
    "deleted scenes" => "deleted",
    "interviews" => "interview",
    "scenes" => "scene",
    "shorts" => "short",
    "trailers" => "trailer",
    "trailer" => "trailer",
    "other" => "other",
    "others" => "other",
    "extras" => "other",
    "extra" => "other",
    "bonus" => "other",
    "bonus features" => "other",
    "special features" => "other",
    "sample" => "sample",
    "samples" => "sample"
  }

  @extra_suffix ~r/[-_ .](trailer|featurette|behindthescenes|deleted|interview|scene|short|other|sample)$/i
  @extra_suffix_kinds %{"behindthescenes" => "behind_the_scenes"}

  @noise ~w(
    2160p 1080p 1080i 720p 576p 480p 4k uhd hdr hdr10 hdr10plus dv dovi sdr hlg
    bluray bdrip brrip bdremux remux web webdl webrip hdtv pdtv dvdrip dvd dvdr hdrip amzn nf dsnp hmax atvp
    x264 x265 h264 h265 hevc avc xvid divx av1 vp9 10bit 8bit hi10p
    aac ac3 eac3 dd ddp dts dtshd dtsx truehd atmos flac mp3 opus lpcm
    proper repack rerip internal limited extended unrated remastered imax uncut theatrical criterion
    complete multi dual dubbed subbed subs vostfr french german spanish italian hindi
  )

  defmodule Info do
    @moduledoc false
    defstruct title: nil,
              year: nil,
              tmdb_id: nil,
              season: nil,
              episodes: [],
              absolute: nil,
              bare: nil,
              lead_number: nil,
              part: nil,
              extra_kind: nil
  end

  defp read(name, where) do
    {tmdb_id, name} = take_tmdb_tag(name)
    text = name |> strip_tags() |> separators()

    case extra_dir(text, where) do
      nil ->
        read_text(text, where)
        |> Map.put(:tmdb_id, tmdb_id)
        |> Map.put(:extra_kind, extra_suffix(text, where))

      kind ->
        %Info{extra_kind: kind, tmdb_id: tmdb_id}
    end
  end

  defp take_tmdb_tag(name) do
    case Regex.run(~r/[\{\[]tmdb(?:id)?[-=](\d+)[\}\]]/i, name) do
      [tag, id] -> {String.to_integer(id), String.replace(name, tag, " ")}
      nil -> {nil, name}
    end
  end

  # {edition-…}, [Group], [ABCD1234] and the like carry nothing we use.
  defp strip_tags(name), do: Regex.replace(~r/\{[^}]*\}|\[[^\]]*\]/, name, " ")

  # Dotted or underscored names use those as spaces; names with spaces keep
  # their dots ("Mr. Robot").
  defp separators(name) do
    name = String.replace(name, "_", " ")

    name =
      if String.contains?(String.trim(name), " "), do: name, else: String.replace(name, ".", " ")

    name |> String.replace(~r/\s+/u, " ") |> String.trim()
  end

  defp extra_dir(text, :dir), do: Map.get(@extra_dirs, String.downcase(text))
  defp extra_dir(_text, :file), do: nil

  defp extra_suffix(text, :file) do
    cond do
      Regex.match?(~r/^sample$/i, text) ->
        "sample"

      match = Regex.run(@extra_suffix, text) ->
        kind = match |> List.last() |> String.downcase()
        Map.get(@extra_suffix_kinds, kind, kind)

      true ->
        nil
    end
  end

  defp extra_suffix(_text, :dir), do: nil

  defp read_text(text, where) do
    markers =
      [
        se_marker(text),
        x_marker(text),
        season_marker(text),
        episode_marker(text),
        specials_marker(text, where),
        part_marker(text),
        noise_marker(text)
      ]
      |> Enum.reject(&is_nil/1)

    {year, year_at} = year(text, markers)

    cut =
      markers
      |> Enum.map(& &1.at)
      |> Enum.concat(List.wrap(year_at))
      |> Enum.min(fn -> String.length(text) end)

    title = text |> String.slice(0, cut) |> clean_title()

    info =
      Enum.reduce(markers, %Info{title: title, year: year}, fn marker, info ->
        Map.merge(info, Map.take(marker, [:season, :episodes, :part]), fn
          :season, nil, new -> new
          :season, old, _ -> old
          :episodes, [], new -> new
          :episodes, old, _ -> old
          _, nil, new -> new
          _, old, _ -> old
        end)
      end)

    info |> bare_or_absolute(text, where, markers)
  end

  defp at(text, {start, _len}), do: String.length(binary_part(text, 0, start))

  # S01E02, S01E02E03, S01E02-E04, S01E02-04
  defp se_marker(text) do
    case Regex.run(~r/\bS(\d{1,2})\s?E(\d{1,3})((?:-?E\d{1,3}|-\d{1,3}(?!\d))*)/i, text,
           return: :index
         ) do
      [whole, s, e, tail] ->
        first = int(text, e)

        rest =
          Regex.scan(~r/\d+/, slice(text, tail)) |> Enum.map(fn [n] -> String.to_integer(n) end)

        ranged? = String.contains?(slice(text, tail), "-")

        episodes =
          case rest do
            [] ->
              [first]

            _ when ranged? and length(rest) == 1 and hd(rest) > first ->
              Enum.to_list(first..hd(rest))

            _ ->
              Enum.uniq([first | rest])
          end

        %{at: at(text, whole), season: int(text, s), episodes: episodes}

      nil ->
        nil
    end
  end

  # 1x02
  defp x_marker(text) do
    case Regex.run(~r/\b(\d{1,2})x(\d{2,3})\b/i, text, return: :index) do
      [whole, s, e] -> %{at: at(text, whole), season: int(text, s), episodes: [int(text, e)]}
      nil -> nil
    end
  end

  # Season 2, Saison 2, Staffel 2, Temporada 2, S02 — a range (S01-S03) is
  # a pack of several seasons, which says nothing about one file.
  defp season_marker(text) do
    words = "season|saison|staffel|temporada|stagione"

    case Regex.run(~r/\b(?:(?:#{words})\s?(\d{1,2})|S(\d{1,2}))\b(\s?-\s?S?\d{1,2}\b)?/i, text,
           return: :index
         ) do
      [whole | groups] ->
        [a, b | range] = groups ++ [nil]
        n = if valid?(a), do: int(text, a), else: int(text, b)
        season = if valid?(List.first(range)), do: nil, else: n
        %{at: at(text, whole), season: season}

      nil ->
        nil
    end
  end

  defp valid?({start, _}) when start >= 0, do: true
  defp valid?(_), do: false

  # Episode 5, Ep 5, E05 (without a season)
  defp episode_marker(text) do
    case Regex.run(
           ~r/\b(?:(?:episode|episodio|[ée]pisode|ep)\.?\s?(\d{1,4})|E(\d{2,4}))\b/i,
           text,
           return: :index
         ) do
      [whole, a | rest] ->
        n = if valid?(a), do: int(text, a), else: int(text, List.first(rest))
        %{at: at(text, whole), episodes: [n]}

      nil ->
        nil
    end
  end

  defp specials_marker(text, :dir) do
    if Regex.match?(~r/^(season\s?0+|specials?)$/i, text), do: %{at: 0, season: 0}, else: nil
  end

  defp specials_marker(_text, :file), do: nil

  # CD1, Disc 2, Disk 1, pt2, part1: parts of one movie or episode (or of
  # a pack, for folders). "Part 2" with a space is left alone: it's often
  # in a title ("Deathly Hallows Part 2").
  defp part_marker(text) do
    case Regex.run(~r/\b(?:(?:cd|disc|disk|dvd)\s?|pt\.?|part)(\d{1,2})\b/i, text, return: :index) do
      [whole, n] -> %{at: at(text, whole), part: int(text, n)}
      nil -> nil
    end
  end

  defp noise_marker(text) do
    Regex.scan(~r/[\p{L}\p{N}+\-]+/u, text, return: :index)
    |> Enum.find(fn [{start, len}] -> noise?(binary_part(text, start, len)) end)
    |> case do
      [index] -> %{at: at(text, index)}
      nil -> nil
    end
  end

  defp noise?(token) do
    t = token |> String.downcase() |> String.replace(~r/[^a-z0-9+]/, "")

    t in @noise or
      Regex.match?(
        ~r/^(\d{3,4}[pi]|[xh]26[45]|ddp?\d+|aac\d+|dts\w*|\d+bit|\d\.\d|[257]\.1|hdr10\+)$/,
        t
      )
  end

  # The year that ends the title: the last plausible one after the start
  # ("2001 A Space Odyssey 1968" is from 1968; "1917" alone is a title). A
  # range is its first year: a show that ran "2019-2023" began in 2019.
  defp year(text, markers) do
    first_marker = markers |> Enum.map(& &1.at) |> Enum.min(fn -> String.length(text) + 1 end)
    max_year = Date.utc_today().year + 2

    range_ends =
      Regex.scan(~r/(?:19|20)\d{2}\s*[-–—]\s*((?:19|20)\d{2})/u, text, return: :index)
      |> MapSet.new(fn [_whole, {start, _len}] -> start end)

    Regex.scan(~r/(?<![\p{L}\p{N}])\(?((?:19|20)\d{2})\)?(?![\p{L}\p{N}])/u, text, return: :index)
    |> Enum.reject(fn [_whole, {start, _len}] -> start in range_ends end)
    |> Enum.map(fn [whole, y] -> {int(text, y), at(text, whole)} end)
    |> Enum.filter(fn {y, at} -> y in 1888..max_year and at > 0 and at <= first_marker end)
    |> List.last()
    |> case do
      nil -> {nil, nil}
      {y, at} -> {y, at}
    end
  end

  # "01", "01 - Pilot" and "Show - 137" number an episode without a season.
  # "01 Pilot" only does inside a season folder (see combine/2), since
  # "21 Jump Street" is a title.
  defp bare_or_absolute(%Info{episodes: [], season: nil} = info, text, :file, markers) do
    head = String.slice(text, 0, cut_at(text, markers))

    with nil <- Regex.run(~r/^(\d{1,3})(?:\s*[-.]\s*.*)?$/, text),
         nil <- Regex.run(~r/^(\d{1,3})\s/, text),
         nil <- Regex.run(~r/^(.+?)\s+-\s+(\d{1,4})(?:v\d)?(?:\s|$)/, head) do
      info
    else
      [_, n] = match ->
        n = String.to_integer(n)

        if String.ends_with?(hd(match), " ") or
             (Regex.match?(~r/^\d{1,3}\s/, text) and
                not Regex.match?(~r/^\d{1,3}\s*[-.]/, text)),
           do: %{info | lead_number: n},
           else: %{info | bare: n, title: nil}

      [_, title, n] ->
        n = String.to_integer(n)
        if n == info.year, do: info, else: %{info | absolute: n, title: clean_title(title)}
    end
  end

  defp bare_or_absolute(info, _text, _where, _markers), do: info

  defp cut_at(text, markers),
    do: markers |> Enum.map(& &1.at) |> Enum.min(fn -> String.length(text) end)

  defp clean_title(text) do
    text
    |> String.replace(~r/[()]/, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.trim_trailing("-")
    |> String.trim_leading("-")
    |> String.trim()
    |> case do
      "" -> nil
      title -> title
    end
  end

  defp int(text, {start, len}), do: text |> binary_part(start, len) |> String.to_integer()
  defp slice(_text, {-1, _}), do: ""
  defp slice(text, {start, len}), do: binary_part(text, start, len)

  # ---- The file and its folders ------------------------------------------

  defp combine(file, parents) do
    nearest = fn field -> Enum.find_value([file | parents], &Map.get(&1, field)) end
    season = file.season || Enum.find_value(parents, & &1.season)

    {episodes, absolute} =
      cond do
        file.episodes != [] -> {file.episodes, nil}
        file.bare && season -> {[file.bare], nil}
        file.lead_number && season -> {[file.lead_number], nil}
        file.bare -> {[], file.bare}
        true -> {[], file.absolute}
      end

    episode? = episodes != [] or absolute != nil or season != nil

    # In a show, a file name without its own episode code names the episode,
    # not the show.
    own_code? = file.episodes != [] or file.season != nil or file.absolute != nil
    file = if episode? and not own_code?, do: %{file | title: nil}, else: file
    source = title_source(file, parents, episode?)

    %Guess{
      title: source && source.title,
      year: (source && source.year) || Enum.find_value(parents, & &1.year) || file.year,
      tmdb_id: nearest.(:tmdb_id),
      season: if(episode? or season != nil, do: season),
      episodes: episodes,
      absolute: absolute,
      part: file.part,
      extra_kind: nearest.(:extra_kind)
    }
  end

  # Episodes take the show's title from the file name, or else from the
  # nearest folder that has one. Movies prefer the nearest segment with a
  # year, since a scene release's folder is often better named than its file.
  defp title_source(file, parents, true = _episode?) do
    if file.title, do: file, else: Enum.find(parents, & &1.title)
  end

  defp title_source(file, parents, false) do
    Enum.find([file | parents], &(&1.title && &1.year)) || if(file.title, do: file) ||
      Enum.find(parents, & &1.title)
  end
end
