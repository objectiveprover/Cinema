defmodule Cinema.Import.Movies do
  @moduledoc "Movie libraries: one title per video (or per set of parts)."
  @behaviour Cinema.Import.Kind

  import Ecto.Query
  alias Cinema.{Match, Naming, Repo, TMDB}
  alias Cinema.Catalog.{MediaFile, Movie, Store}

  @impl true
  def match(%{guess: guess}, manual) do
    cond do
      id = manual["tmdb_id"] ->
        {:ok, %{tmdb_id: id}}

      guess.tmdb_id ->
        {:ok, %{tmdb_id: guess.tmdb_id}}

      guess.title == nil ->
        {:unmatched, %{reason: "The name doesn't say which movie this is.", candidates: []}}

      true ->
        search(guess.title, guess.year)
    end
  end

  defp search(title, year) do
    with {:ok, results} <- results(title, year) do
      ranked = results |> Enum.map(&Match.candidate/1) |> Match.rank(title, year)

      case Match.assess(ranked, year) do
        {:confident, c} ->
          {:ok, %{tmdb_id: c.tmdb_id}}

        {:ambiguous, []} ->
          {:unmatched,
           %{reason: "Nothing on TMDB is called “#{label(title, year)}”.", candidates: []}}

        {:ambiguous, ranked} ->
          {:unmatched,
           %{
             reason: "More than one movie could be “#{label(title, year)}”.",
             candidates: Enum.take(ranked, 6)
           }}
      end
    end
  end

  # A wrong year in the name shouldn't hide the right movie.
  defp results(title, year) do
    case TMDB.search_movie(title, year) do
      {:ok, %{"results" => []}} when year != nil -> results(title, nil)
      {:ok, %{"results" => results}} -> {:ok, results}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  defp label(title, nil), do: title
  defp label(title, year), do: "#{title} (#{year})"

  @impl true
  def catalogue(library, tmdb_id, opts \\ []) do
    with {:ok, details} <- TMDB.movie(tmdb_id, opts),
         {:ok, _} <- TMDB.movie_images(tmdb_id, opts) do
      Store.upsert_movie(library, tmdb_id, details)
    else
      {:error, :not_found} -> {:error, "TMDB has no movie #{tmdb_id}."}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  @impl true
  def resolve(video, _match, %Movie{} = movie), do: {:ok, %{movie: movie, part: video.guess.part}}

  @impl true
  def existing(%{movie: movie}) do
    Repo.all(
      from f in MediaFile, where: f.movie_id == ^movie.id and f.role == "movie" and not f.missing
    )
  end

  @impl true
  def destination(%{movie: m, part: part}, ext, opts),
    do:
      Path.join(
        m.dir_path,
        Naming.movie_file(m.title, m.year, ext, label: opts[:label], part: part)
      )

  @impl true
  def extras_dir(%Movie{dir_path: dir}, _season), do: dir

  @impl true
  def file_fields(%{movie: movie}), do: {%{role: "movie", movie_id: movie.id}, []}

  @impl true
  def describe(%{movie: m}), do: Naming.with_year(m.title, m.year)
end
