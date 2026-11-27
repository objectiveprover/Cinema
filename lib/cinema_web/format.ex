defmodule CinemaWeb.Format do
  @moduledoc "How numbers, times and sizes read on the pages (pure)."

  @doc "Minutes as `2 h 50 min` or `47 min`."
  def runtime(nil), do: nil
  def runtime(min) when min < 60, do: "#{min} min"
  def runtime(min) when rem(min, 60) == 0, do: "#{div(min, 60)} h"
  def runtime(min), do: "#{div(min, 60)} h #{rem(min, 60)} min"

  @doc "Seconds as minutes for runtimes."
  def seconds(nil), do: nil
  def seconds(s), do: runtime(max(round(s / 60), 1))

  @doc "Bytes as `1.4 GB` (or TB, MB, kB)."
  def size(nil), do: nil
  def size(0), do: "0 kB"
  def size(b) when b >= 1_000_000_000_000, do: "#{Float.round(b / 1_000_000_000_000, 1)} TB"
  def size(b) when b >= 1_000_000_000, do: "#{Float.round(b / 1_000_000_000, 1)} GB"
  def size(b) when b >= 1_000_000, do: "#{round(b / 1_000_000)} MB"
  def size(b), do: "#{max(round(b / 1000), 1)} kB"

  @doc "`S01E03`, or `S01E03–E04` for a file holding two."
  def code(season, [first | _] = numbers) do
    last = List.last(numbers)
    base = "S#{pad(season)}E#{pad(first)}"
    if last != first, do: base <> "–E#{pad(last)}", else: base
  end

  def pad(n), do: n |> to_string() |> String.pad_leading(2, "0")

  @doc "The last two digits of a year: `/95`."
  def short_year(nil), do: nil
  def short_year(y), do: "/" <> (y |> rem(100) |> pad())

  @doc "A date as `15 Dec 1995`."
  def date(nil), do: nil
  def date(%Date{} = d), do: Calendar.strftime(d, "%-d %b %Y")

  @doc "Names joined by commas."
  def names(people), do: Enum.map_join(people, ", ", & &1["name"])

  @doc "A season's name: `Season 1`, or `Specials`."
  def season(0), do: "Specials"
  def season(n), do: "Season #{n}"

  @doc """
  A season's heading in a show of type `kind`: an anthology's season with
  its own name is `Season 3: Devil in Silver`; otherwise as `season/1`.
  """
  def season_title(kind, n, name) do
    if kind == "anthology" and n != 0 and name not in [nil, ""] and name != season(n),
      do: "#{season(n)}: #{name}",
      else: season(n)
  end

  @doc "An image URL at `size`, or nil."
  def image(nil, _size), do: nil
  def image(path, size), do: "/images/#{size}#{path}"

  @doc "Audio tracks as `English 5.1, Japanese 2.0`."
  def audio(%{"audio" => tracks}) when is_list(tracks) and tracks != [] do
    tracks
    |> Enum.map(fn t ->
      [language(t["language"]), channels(t["channels"])]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> String.capitalize()
    end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.join(", ")
  end

  def audio(_), do: nil

  defp language(code) when code in [nil, "und", "unk"], do: nil
  defp language(code), do: Cinema.Languages.name(code)

  defp channels(1), do: "mono"
  defp channels(2), do: "stereo"
  defp channels(6), do: "5.1"
  defp channels(8), do: "7.1"
  defp channels(_), do: nil

  @doc "A video stream as `1080p HEVC HDR`."
  def video(%{"video" => %{} = v}) do
    [
      Cinema.Probe.resolution_label(%{width: v["width"], height: v["height"]}),
      codec(v["codec"]),
      (v["dolby_vision"] && "Dolby Vision") || (v["hdr"] && "HDR")
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join(" ")
  end

  def video(_), do: nil

  @doc """
  One version of a video, to tell it from the others: its picture and its
  container, as `1080p HEVC HDR · MKV`.
  """
  def version(file) do
    picture =
      case video(file.probe) do
        text when text in [nil, ""] -> file.version_label
        text -> text
      end

    container = file.path |> Path.extname() |> String.trim_leading(".") |> String.upcase()

    [picture, container] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
  end

  defp codec("h264"), do: "H.264"
  defp codec("hevc"), do: "HEVC"
  defp codec("av1"), do: "AV1"
  defp codec(nil), do: nil
  defp codec(other), do: String.upcase(other)

  @doc "Subtitle languages from sidecar files and embedded text tracks."
  def subtitles(file) do
    sidecars = Enum.map(file.subtitles, & &1.language)

    embedded =
      for t <- (file.probe || %{})["subtitles"] || [],
          do: Cinema.Languages.code(t["language"]) || t["language"]

    (sidecars ++ embedded)
    |> Enum.reject(&(&1 in [nil, "und"]))
    |> Enum.uniq()
    |> Enum.map_join(", ", &Cinema.Languages.name/1)
    |> case do
      "" -> nil
      text -> text
    end
  end
end
