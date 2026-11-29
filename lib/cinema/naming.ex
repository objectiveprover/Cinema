defmodule Cinema.Naming do
  @moduledoc """
  File and folder names in the libraries (pure).

      Movies/Heat (1995) {tmdb-949}/Heat (1995).mkv
      TV Shows/Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Secrets.mkv

  The `{tmdb-N}` tag on the title folder is understood by Plex and Jellyfin,
  and lets Cinema find the title again without searching.
  """

  @max_bytes 255

  @extra_dirs %{
    "featurette" => "Featurettes",
    "behind_the_scenes" => "Behind The Scenes",
    "deleted" => "Deleted Scenes",
    "interview" => "Interviews",
    "scene" => "Scenes",
    "short" => "Shorts",
    "trailer" => "Trailers",
    "other" => "Other",
    "sample" => "Other"
  }

  @doc "The folder name for each extra kind."
  def extra_dir(kind), do: Map.fetch!(@extra_dirs, kind)

  def extra_kinds, do: Map.keys(@extra_dirs)

  @doc "An extra's file inside its kind's folder: `Title.ext`."
  def extra_file(title, ext) do
    case sanitize(to_string(title)) do
      "" -> fit("Extra", ext)
      name -> fit(name, ext)
    end
  end

  @doc """
  The title to show and to name files with: the original title when it's
  written in Latin script, otherwise the (English) title.
  """
  def display_title(original, title) do
    if is_binary(original) and original != "" and latin?(original), do: original, else: title
  end

  @doc "Whether every letter in `text` is a Latin letter."
  def latin?(text), do: Regex.match?(~r/^(?:\p{Latin}|\P{L})*$/u, text)

  @doc """
  Makes `text` safe as a file name on any common filesystem.

  * `:` becomes ` - ` and `/` becomes `-`
  * `\\ * ? " < > |` and control characters are dropped
  * whitespace is collapsed, and leading/trailing dots and spaces trimmed
  """
  def sanitize(text) do
    text
    |> String.replace(~r/\s*:\s*/u, " - ")
    |> String.replace("/", "-")
    |> String.replace(~r/[\\*?"<>|\x00-\x1f\x7f]/u, "")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.trim_trailing(".")
    |> String.trim_leading(".")
    |> String.trim()
  end

  @doc "`Title (Year)`, or just `Title` without a year."
  def with_year(title, nil), do: sanitize(title)
  def with_year(title, year), do: "#{sanitize(title)} (#{year})"

  @doc "A title's folder: `Title (Year) {tmdb-N}`."
  def title_dir(title, year, tmdb_id), do: fit("#{with_year(title, year)} {tmdb-#{tmdb_id}}", "")

  @doc "`Season 01`."
  def season_dir(number), do: "Season #{pad(number)}"

  @doc """
  A movie file: `Title (Year)[ - label].ext`, with ` - partN` for a movie
  split over several files.
  """
  def movie_file(title, year, ext, opts \\ []) do
    suffix =
      [opts[:label], opts[:part] && "part#{opts[:part]}"]
      |> Enum.reject(&is_nil/1)
      |> Enum.map_join(&(" - " <> &1))

    fit(with_year(title, year) <> suffix, ext)
  end

  @doc """
  An episode file: `Show (Year) - S01E01[-E02][ - Title[ & Title]][ - label][ - partN].ext`.
  `episodes` is a list of `{episode_number, title}`, all in `season`;
  `part:` is the part of an episode split over several files.
  Generic titles ("Episode 5") are left out; the title part is shortened
  when the name would be too long.
  """
  def episode_file(show, year, season, episodes, ext, opts \\ []) do
    numbers = episodes |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    code = "S#{pad(season)}E#{pad(List.first(numbers))}" <> range_suffix(numbers)

    titles =
      episodes
      |> Enum.map(&elem(&1, 1))
      |> Enum.reject(&(is_nil(&1) or placeholder?(&1)))
      |> Enum.map(&sanitize/1)
      |> Enum.uniq()
      |> Enum.join(" & ")

    head = "#{with_year(show, year)} - #{code}"

    label =
      [opts[:label], opts[:part] && "part#{opts[:part]}"]
      |> Enum.reject(&is_nil/1)
      |> Enum.map_join(&(" - " <> &1))

    room = @max_bytes - byte_size(head) - byte_size(label) - byte_size(ext) - 3

    title_part =
      case truncate(titles, room) do
        "" -> ""
        t -> " - " <> t
      end

    fit(head <> title_part <> label, ext)
  end

  defp range_suffix([_]), do: ""
  defp range_suffix(numbers), do: "-E#{pad(List.last(numbers))}"

  @doc "Whether an episode title is a generic placeholder like \"Episode 5\"."
  def placeholder?(title),
    do:
      Regex.match?(
        ~r/^\s*(episode|ep\.?|chapter|cap[ií]tulo|episodio|folge|[ée]pisode)\s*\d+\s*$/iu,
        title
      )

  @doc """
  A subtitle next to a video: `<video base>.<lang>[.sdh][.forced][.N].ext`.
  """
  def subtitle_file(video_base, ext, opts \\ []) do
    parts =
      [
        video_base,
        opts[:language],
        opts[:sdh] && "sdh",
        opts[:forced] && "forced",
        opts[:n] && to_string(opts[:n])
      ]
      |> Enum.reject(&(&1 in [nil, false, ""]))

    Enum.join(parts, ".") <> ext
  end

  @doc "Zero-padded to two digits."
  def pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  # Keeps base + ext within the filesystem's name limit.
  defp fit(base, ext), do: truncate(base, @max_bytes - byte_size(ext)) <> ext

  defp truncate(text, max) when byte_size(text) <= max, do: text
  defp truncate(_text, max) when max <= 0, do: ""

  defp truncate(text, max) do
    text
    |> String.graphemes()
    |> Enum.reduce_while("", fn g, acc ->
      if byte_size(acc) + byte_size(g) <= max, do: {:cont, acc <> g}, else: {:halt, acc}
    end)
    |> String.trim_trailing()
  end
end
