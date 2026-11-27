defmodule Cinema.Catalog.SeasonSource do
  @moduledoc """
  Where a show's season comes from when it isn't the show's own TMDB
  season: an anthology's season that TMDB lists as a show of its own
  ("The Terror: Devil in Silver" as season 3 of "The Terror").

  Every request for a season's data goes through `target/2` or `for_show/1`,
  so the season keeps its number in the library while its data comes from
  the other entry.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Cinema.Repo
  alias Cinema.Catalog.Show

  schema "season_sources" do
    belongs_to :show, Show
    field :season_number, :integer
    field :tmdb_id, :integer
    field :tmdb_season, :integer
    field :name, :string
  end

  @doc "A show's sourced seasons: `%{season_number => source}`."
  def for_show(%Show{id: nil}), do: %{}

  def for_show(%Show{id: id}),
    do:
      Repo.all(from s in __MODULE__, where: s.show_id == ^id)
      |> Map.new(&{&1.season_number, &1})

  @doc "Season `n` of `show` comes from season `tmdb_season` of the TMDB show `tmdb_id`."
  def put(%Show{id: show_id}, n, tmdb_id, tmdb_season, name) do
    Repo.insert(
      %__MODULE__{
        show_id: show_id,
        season_number: n,
        tmdb_id: tmdb_id,
        tmdb_season: tmdb_season,
        name: name
      },
      on_conflict: {:replace, [:tmdb_id, :tmdb_season, :name]},
      conflict_target: [:show_id, :season_number]
    )
  end

  @doc "Copies `sources` (from `for_show/1`) onto another show."
  def copy(sources, %Show{} = show) do
    Enum.each(sources, fn {n, s} -> put(show, n, s.tmdb_id, s.tmdb_season, s.name) end)
  end

  @doc "The TMDB shows a library's show takes seasons from."
  def source_ids(library_id, tmdb_id),
    do:
      Repo.all(
        from s in __MODULE__,
          join: show in Show,
          on: show.id == s.show_id,
          where: show.library_id == ^library_id and show.tmdb_id == ^tmdb_id,
          distinct: true,
          select: s.tmdb_id
      )

  @doc "The TMDB `{show, season}` that season `n` of a show is read from."
  def target(%Show{id: id, tmdb_id: tmdb_id}, n) do
    case Repo.get_by(__MODULE__, show_id: id, season_number: n) do
      nil -> {tmdb_id, n}
      s -> {s.tmdb_id, s.tmdb_season}
    end
  end

  @doc """
  A season response from another entry, numbered `n` and named `name`, with
  its episodes numbered as season `n` too (pure).
  """
  def relabel(season, n, name) do
    episodes = Enum.map(season["episodes"] || [], &Map.put(&1, "season_number", n))

    season
    |> Map.merge(%{"season_number" => n, "episodes" => episodes})
    |> then(&if(name in [nil, ""], do: &1, else: Map.put(&1, "name", name)))
  end

  @doc """
  The season's name, from the other entry's name without the show's own
  (pure): "The Terror: Devil in Silver" in "The Terror" is "Devil in Silver".
  """
  def season_name(parent, source) do
    prefix = ~r/^\s*#{Regex.escape(String.trim(parent))}\s*[:\-–—]\s*/iu

    case Regex.replace(prefix, source, "") do
      "" -> source
      rest -> rest
    end
  end
end
