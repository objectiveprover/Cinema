defmodule Cinema.Catalog.Store do
  @moduledoc """
  Writes TMDB data into the catalogue: the display fields of movies, shows,
  seasons and every episode. A title keeps its folder and the date it was
  first added when its data is refreshed.
  """
  import Ecto.Query
  alias Cinema.{Naming, Repo, TMDB}
  alias Cinema.Catalog.{Episode, Movie, Season, Show}
  alias Cinema.Libraries.Library

  def upsert_movie(%Library{id: library_id}, tmdb_id, details) do
    fields = TMDB.movie_fields(details)

    case Repo.get_by(Movie, library_id: library_id, tmdb_id: tmdb_id) do
      nil ->
        %Movie{
          library_id: library_id,
          tmdb_id: tmdb_id,
          dir_path: Naming.title_dir(fields.title, fields.year, tmdb_id),
          added_at: now()
        }
        |> Ecto.Changeset.change(fields)
        |> Repo.insert()

      movie ->
        movie |> Ecto.Changeset.change(fields) |> Repo.update()
    end
  end

  @doc "The show, and every season and episode in `seasons` (season responses)."
  def upsert_show(%Library{id: library_id}, tmdb_id, details, seasons) do
    fields = TMDB.show_fields(details)

    Repo.transaction(fn ->
      show =
        case Repo.get_by(Show, library_id: library_id, tmdb_id: tmdb_id) do
          nil ->
            %Show{
              library_id: library_id,
              tmdb_id: tmdb_id,
              dir_path: Naming.title_dir(fields.name, fields.year, tmdb_id),
              added_at: now(),
              last_added_at: now()
            }
            |> Ecto.Changeset.change(fields)
            |> Repo.insert!()

          show ->
            show |> Ecto.Changeset.change(fields) |> Repo.update!()
        end

      Enum.each(seasons, &upsert_season(show, &1))
      show
    end)
  end

  defp upsert_season(show, data) do
    fields = TMDB.season_fields(data)

    season =
      case Repo.get_by(Season, show_id: show.id, season_number: fields.season_number) do
        nil -> Repo.insert!(struct(Season, Map.put(fields, :show_id, show.id)))
        season -> season |> Ecto.Changeset.change(fields) |> Repo.update!()
      end

    rows =
      for e <- data["episodes"] || [] do
        e
        |> TMDB.episode_fields()
        |> Map.merge(%{
          show_id: show.id,
          season_id: season.id,
          season_number: season.season_number
        })
      end

    if rows != [] do
      Repo.insert_all(Episode, rows,
        on_conflict:
          {:replace,
           [:season_id, :name, :overview, :air_date, :runtime, :still_path, :vote_average]},
        conflict_target: [:show_id, :season_number, :episode_number]
      )
    end

    # The response replaces what was catalogued: episodes it no longer lists
    # go, unless a file holds them.
    numbers = Enum.map(rows, & &1.episode_number)

    Repo.delete_all(
      from e in Episode,
        where:
          e.show_id == ^show.id and e.season_number == ^season.season_number and
            e.episode_number not in ^numbers and
            e.id not in subquery(from fe in "file_episodes", select: fe.episode_id)
    )
  end

  @doc "The episodes of a show with these numbers, in order (missing ones left out)."
  def episodes(%Show{id: show_id}, season, numbers) do
    Repo.all(
      from e in Episode,
        where:
          e.show_id == ^show_id and e.season_number == ^season and e.episode_number in ^numbers,
        order_by: e.episode_number
    )
  end

  @doc "A season's episodes, in order."
  def season_episodes(%Show{id: show_id}, season) do
    Repo.all(
      from e in Episode,
        where: e.show_id == ^show_id and e.season_number == ^season,
        order_by: e.episode_number
    )
  end

  @doc "Marks a show as having new episodes now (it moves up on Home)."
  def touch_show(%Show{id: id}),
    do: Repo.update_all(from(s in Show, where: s.id == ^id), set: [last_added_at: now()])

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
