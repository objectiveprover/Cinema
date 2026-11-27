defmodule Cinema.Import.Shows do
  @moduledoc """
  TV libraries: each video is one or more episodes of a show. Episodes are
  found by season and episode number, or by absolute number (anime), using
  the show's "absolute" episode group when TMDB has one.
  """
  @behaviour Cinema.Import.Kind

  import Ecto.Query
  alias Cinema.{Match, Naming, Repo, TMDB}
  alias Cinema.Catalog.{MediaFile, SeasonSource, Show, Store}
  alias Cinema.Libraries.Library

  @impl true
  def match(%{guess: guess}, manual) do
    numbers = %{
      season: manual["season"] || guess.season,
      episodes: manual["episodes"] || guess.episodes,
      absolute: if(manual["episodes"], do: nil, else: guess.absolute)
    }

    cond do
      id = manual["tmdb_id"] ->
        {:ok, Map.put(numbers, :tmdb_id, id)}

      guess.tmdb_id ->
        {:ok, Map.put(numbers, :tmdb_id, guess.tmdb_id)}

      guess.title == nil ->
        {:unmatched, %{reason: "The name doesn't say which show this is.", candidates: []}}

      true ->
        with {:ok, id} <- search(guess.title, guess.year),
             do: {:ok, Map.put(numbers, :tmdb_id, id)}
    end
  end

  defp search(title, year) do
    with {:ok, results} <- results(title, year) do
      ranked = results |> Enum.map(&Match.candidate/1) |> Match.rank(title, year)

      case Match.assess(ranked, year) do
        {:confident, c} ->
          {:ok, c.tmdb_id}

        {:ambiguous, []} ->
          {:unmatched, %{reason: "No show on TMDB is called “#{title}”.", candidates: []}}

        {:ambiguous, ranked} ->
          {:unmatched,
           %{reason: "More than one show could be “#{title}”.", candidates: Enum.take(ranked, 6)}}
      end
    end
  end

  defp results(title, year) do
    case TMDB.search_tv(title, year) do
      {:ok, %{"results" => []}} when year != nil -> results(title, nil)
      {:ok, %{"results" => results}} -> {:ok, results}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  @doc """
  Catalogues the show `tmdb_id` with all its seasons. A season the user
  took from another TMDB entry (`Cinema.Catalog.SeasonSource`) is read from
  there; `opts[:sources]` gives those instead of the stored ones.
  """
  @impl true
  def catalogue(library, tmdb_id, opts \\ []) do
    sources = opts[:sources] || stored_sources(library, tmdb_id)

    with {:ok, details} <- TMDB.tv(tmdb_id, opts),
         {:ok, _} <- TMDB.tv_images(tmdb_id, opts),
         numbers = Enum.map(details["seasons"] || [], & &1["season_number"]),
         {:ok, seasons} <-
           seasons(tmdb_id, Enum.uniq(numbers ++ Map.keys(sources)), sources, opts) do
      Store.upsert_show(library, tmdb_id, details, seasons)
    else
      {:error, :not_found} -> {:error, "TMDB has no show #{tmdb_id}."}
      {:error, message} when is_binary(message) -> {:error, message}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  @impl true
  def refresh_seasons(%Show{} = show, numbers) do
    with {:ok, details} <- TMDB.tv(show.tmdb_id, force: true),
         {:ok, seasons} <-
           seasons(show.tmdb_id, numbers, SeasonSource.for_show(show), force: true) do
      Store.upsert_show(%Library{id: show.library_id}, show.tmdb_id, details, seasons)
    else
      {:error, :not_found} -> {:error, "TMDB has no show #{show.tmdb_id}."}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  defp stored_sources(library, tmdb_id) do
    case Repo.get_by(Show, library_id: library.id, tmdb_id: tmdb_id) do
      nil -> %{}
      show -> SeasonSource.for_show(show)
    end
  end

  # Each season from where it comes: the show's own, or another entry's
  # season renumbered as this one.
  defp seasons(tmdb_id, numbers, sources, opts) do
    numbers
    |> Enum.sort()
    |> Enum.reduce_while({:ok, []}, fn n, {:ok, acc} ->
      case season(tmdb_id, n, sources[n], opts) do
        {:ok, season} -> {:cont, {:ok, [season | acc]}}
        {:error, :not_found} -> {:cont, {:ok, acc}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp season(tmdb_id, n, nil, opts), do: TMDB.season(tmdb_id, n, opts)

  defp season(_tmdb_id, n, %SeasonSource{} = source, opts) do
    with {:ok, season} <- TMDB.season(source.tmdb_id, source.tmdb_season, opts),
         do: {:ok, SeasonSource.relabel(season, n, source.name)}
  end

  @impl true
  def resolve(_video, match, %Show{} = show) do
    case numbers(match, show) do
      {:ok, season, numbers} ->
        episodes = Store.episodes(show, season, numbers)

        if length(episodes) == length(numbers),
          do: {:ok, %{show: show, season: season, episodes: episodes}},
          else:
            {:not_listed, season, "TMDB doesn't list #{code(season, numbers)} for #{show.name}."}

      {:unmatched, reason} ->
        {:unmatched, reason}
    end
  end

  defp numbers(%{episodes: [_ | _] = eps, season: season}, _show),
    do: {:ok, season || 1, Enum.sort(eps)}

  defp numbers(%{absolute: n}, show) when is_integer(n) do
    case Match.absolute_to_episode(n, absolute_order(show)) do
      {season, episode} ->
        {:ok, season, [episode]}

      nil ->
        {:unmatched,
         "Episode #{n} (counted from the first) isn't listed on TMDB for #{show.name}."}
    end
  end

  defp numbers(%{season: season}, _show) when is_integer(season),
    do: {:unmatched, "The name doesn't say which episode of season #{season} this is."}

  defp numbers(_, _show), do: {:unmatched, "The name doesn't say which episode this is."}

  # TMDB's "absolute" episode group (type 2) if the show has one, otherwise
  # the regular seasons in order.
  defp absolute_order(show) do
    with {:ok, details} <- TMDB.tv(show.tmdb_id),
         %{"id" => group_id} <-
           Enum.find(get_in(details, ["episode_groups", "results"]) || [], &(&1["type"] == 2)),
         {:ok, group} <- TMDB.episode_group(group_id) do
      group["groups"]
      |> Enum.sort_by(& &1["order"])
      |> Enum.flat_map(fn g -> g["episodes"] |> Enum.sort_by(& &1["order"]) end)
      |> Enum.map(&{&1["season_number"], &1["episode_number"]})
    else
      _ ->
        Repo.all(
          from e in Cinema.Catalog.Episode,
            where: e.show_id == ^show.id,
            select: {e.season_number, e.episode_number}
        )
        |> Match.regular_order()
    end
  end

  defp code(season, numbers),
    do: "S#{Naming.pad(season)}" <> Enum.map_join(numbers, &"E#{Naming.pad(&1)}")

  @impl true
  def existing(%{episodes: episodes}) do
    ids = Enum.map(episodes, & &1.id)

    Repo.all(
      from f in MediaFile,
        join: fe in "file_episodes",
        on: fe.file_id == f.id,
        where: fe.episode_id in ^ids and not f.missing,
        distinct: true
    )
  end

  @impl true
  def destination(%{show: show, season: season, episodes: episodes}, ext, opts) do
    name =
      Naming.episode_file(
        show.name,
        show.year,
        season,
        Enum.map(episodes, &{&1.episode_number, &1.name}),
        ext,
        label: opts[:label]
      )

    Path.join([show.dir_path, Naming.season_dir(season), name])
  end

  @impl true
  def extras_dir(%Show{dir_path: dir}, nil), do: dir
  def extras_dir(%Show{dir_path: dir}, season), do: Path.join(dir, Naming.season_dir(season))

  @impl true
  def file_fields(%{show: show, season: season, episodes: episodes}),
    do: {%{role: "episode", show_id: show.id, season_number: season}, episodes}

  @impl true
  def describe(%{show: show, season: season, episodes: episodes}),
    do: "#{show.name} #{code(season, Enum.map(episodes, & &1.episode_number))}"
end
