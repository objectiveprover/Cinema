defmodule Cinema.Import.Attention do
  @moduledoc """
  "Needs attention" for TV libraries (pure): every held release's files,
  regrouped by series, then season, both read from the files' paths, so a
  series is listed once however many releases (folders) it came in.

  Files whose path gives no season are the series' loose episodes, listed
  directly under it.
  """
  alias Cinema.Match

  @doc """
  The series of `items` (held TV releases with videos), in the order they
  came. `known` holds what the caller looked up:

  * `shows`: TMDB id => `%{name, kind, seasons: %{number => name}}`
  * `by_title`: `{library_id, normalized title}` => TMDB id of the library's
    show with that name

  Each series is `%{key, id, library_id, title, name, tmdb_id, kind, items,
  loose, seasons, subtitles}`; rows are `%{item, file}`, and each season is
  `%{number, name, rows, matched}`, `matched` when every one of its videos is.
  """
  def series(items, known) do
    rows = for item <- items, file <- item.files, do: %{item: item, file: file}
    {videos, subtitles} = Enum.split_with(rows, &video?(&1.file))

    subtitle_key = item_keys(videos)
    by_key = Enum.group_by(videos, &key/1)

    subs_by_key =
      Enum.group_by(subtitles, &Map.get(subtitle_key, &1.item.id, {:item, &1.item.id}))

    videos
    |> Enum.map(&key/1)
    |> Enum.uniq()
    |> Enum.map(&build(&1, Map.fetch!(by_key, &1), Map.get(subs_by_key, &1, []), known))
  end

  defp video?(file), do: file["type"] in [nil, "video"]

  @doc "A row's series key: its library and the title its path gives."
  def key(row), do: {row.item.library_id, Match.normalize(title(row))}

  defp title(%{item: item, file: file}),
    do: get_in(file, ["guess", "title"]) || item.inbox_path

  # A release's subtitles go with the series most of its videos are in.
  defp item_keys(videos) do
    videos
    |> Enum.group_by(& &1.item.id)
    |> Map.new(fn {id, rows} ->
      {id, rows |> Enum.frequencies_by(&key/1) |> Enum.max_by(&elem(&1, 1)) |> elem(0)}
    end)
  end

  defp build({library_id, normalized} = key, rows, subtitles, known) do
    title = title(hd(rows))
    tmdb_id = series_show(rows, Map.get(known.by_title, key), title, known.shows)
    show = Map.get(known.shows, tmdb_id, %{})
    {loose, seasonal} = Enum.split_with(rows, &is_nil(season_of(&1.file)))

    %{
      key: key,
      id: "#{library_id}-#{normalized}",
      library_id: library_id,
      title: title,
      name: show[:name] || title,
      tmdb_id: tmdb_id,
      kind: show[:kind],
      items: rows |> Enum.map(& &1.item) |> Enum.uniq_by(& &1.id),
      loose: Enum.sort_by(loose, &order/1),
      seasons: seasons(seasonal, show[:seasons] || %{}),
      subtitles: subtitles
    }
  end

  # The series' show on TMDB: of the library's show with its title and the
  # shows its files were matched to, the one whose name is closest to the
  # title (then the one most files have). A season matched by hand to
  # another entry doesn't make that entry the series.
  defp series_show(rows, by_title, title, shows) do
    counts =
      rows
      |> Enum.map(& &1.file["tmdb_id"])
      |> Enum.filter(&is_integer/1)
      |> Enum.frequencies()

    [by_title | Map.keys(counts)]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.max_by(
      fn id ->
        name = get_in(shows, [id, :name]) || ""
        {Match.similarity(name, title), Map.get(counts, id, 0)}
      end,
      fn -> nil end
    )
  end

  defp seasons(rows, names) do
    rows
    |> Enum.group_by(&season_of(&1.file))
    |> Enum.map(fn {n, rows} ->
      %{
        number: n,
        name: names[n],
        rows: Enum.sort_by(rows, &order/1),
        matched: Enum.all?(rows, &(&1.file["status"] == "matched"))
      }
    end)
    |> Enum.sort_by(&{&1.number == 0, &1.number})
  end

  @doc "The season a file row is in: the one Cinema tried, else the one its name gives."
  def season_of(file), do: file["season"] || get_in(file, ["guess", "season"])

  defp order(%{file: file}) do
    guess = file["guess"] || %{}
    {List.first(guess["episodes"] || []) || guess["absolute"] || 0, file["path"]}
  end

  @doc "The video paths of a series' season, by release: `[{item, [path]}]`."
  def season_files(series, season) do
    series.seasons
    |> Enum.find(%{rows: []}, &(&1.number == season))
    |> Map.fetch!(:rows)
    |> by_item()
  end

  @doc "Every video path of a series, by release: `[{item, [path]}]`."
  def series_files(series),
    do: by_item(series.loose ++ Enum.flat_map(series.seasons, & &1.rows))

  defp by_item(rows) do
    rows
    |> Enum.group_by(& &1.item.id)
    |> Enum.map(fn {_id, rows} -> {hd(rows).item, Enum.map(rows, & &1.file["path"])} end)
  end
end
