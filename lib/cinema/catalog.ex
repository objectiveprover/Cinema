defmodule Cinema.Catalog do
  @moduledoc """
  What the pages show. A title appears only when it has a file that's
  present; a show's episode list has every episode TMDB lists, with the
  file (if any) of each.
  """
  import Ecto.Query
  alias Cinema.{Match, Progress, Repo}
  alias Cinema.Catalog.{Episode, MediaFile, Movie, Season, Show}
  alias Cinema.Libraries.Library

  defp movie_ids_with_files,
    do: from(f in MediaFile, where: f.role == "movie" and not f.missing, select: f.movie_id)

  defp show_ids_with_files,
    do: from(f in MediaFile, where: f.role == "episode" and not f.missing, select: f.show_id)

  defp base(%Library{kind: "movies", id: id}),
    do:
      from(m in Movie,
        as: :title,
        where: m.library_id == ^id and m.id in subquery(movie_ids_with_files())
      )

  defp base(%Library{kind: "shows", id: id}),
    do:
      from(s in Show,
        as: :title,
        where: s.library_id == ^id and s.id in subquery(show_ids_with_files())
      )

  @doc "The most recently added titles (for shows: with the newest episodes)."
  def latest(%Library{kind: "movies"} = library, limit),
    do:
      library
      |> base()
      |> order_by([m], desc: m.added_at, desc: m.id)
      |> limit(^limit)
      |> Repo.all()

  def latest(%Library{kind: "shows"} = library, limit),
    do:
      library
      |> base()
      |> order_by([s], desc: s.last_added_at, desc: s.id)
      |> limit(^limit)
      |> Repo.all()

  def count(library), do: library |> base() |> Repo.aggregate(:count)

  @doc """
  The movies and shows named by `refs` (`{"movie" | "show", id}`), keyed by
  ref. Refs to titles that no longer exist are left out.
  """
  def by_refs(refs) do
    ids = fn type -> for {^type, id} <- refs, uniq: true, do: id end

    Enum.concat(
      Repo.all(from m in Movie, where: m.id in ^ids.("movie"), select: {{"movie", m.id}, m}),
      Repo.all(from s in Show, where: s.id in ^ids.("show"), select: {{"show", s.id}, s})
    )
    |> Map.new()
  end

  @doc """
  The titles of `library` called `name` (compared as `Match.normalize/1`
  does: case, punctuation and a leading article don't matter), from `year`
  when it's given. Each has only its id, name and year.
  """
  def named(library, name, year) do
    key = Match.normalize(name)

    library
    |> base()
    |> select_name(library)
    |> Repo.all()
    |> Enum.filter(&(Match.normalize(name_of(&1)) == key and year in [nil, &1.year]))
  end

  defp select_name(query, %Library{kind: "movies"}),
    do: select(query, [title: t], struct(t, [:id, :title, :year]))

  defp select_name(query, %Library{kind: "shows"}),
    do: select(query, [title: t], struct(t, [:id, :name, :year]))

  defp name_of(%Movie{title: title}), do: title
  defp name_of(%Show{name: name}), do: name

  @doc """
  The titles of a library, filtered and sorted. Options (all optional):
  `sort` ("title", "year", "added"), `genre`, `q` (search), `unwatched`.
  """
  def browse(%Library{} = library, opts \\ %{}) do
    library
    |> base()
    |> filter_genre(opts["genre"])
    |> filter_search(library, opts["q"])
    |> filter_unwatched(library, opts["unwatched"] in ["1", "true", true])
    |> sort(library, opts["sort"])
    |> Repo.all()
  end

  defp filter_genre(query, genre) when genre in [nil, ""], do: query

  defp filter_genre(query, genre),
    do:
      where(
        query,
        [title: t],
        fragment("EXISTS (SELECT 1 FROM json_each(?) WHERE value = ?)", t.genres, ^genre)
      )

  defp filter_search(query, _library, q) when q in [nil, ""], do: query

  defp filter_search(query, library, q) do
    pattern = "%" <> (q |> Match.normalize() |> String.replace(~r/[%_]/, "")) <> "%"
    raw = "%" <> String.replace(q, ~r/[%_]/, "") <> "%"

    case library.kind do
      "movies" ->
        where(query, [title: t], like(t.sort_title, ^pattern) or like(t.original_title, ^raw))

      "shows" ->
        where(query, [title: t], like(t.sort_name, ^pattern) or like(t.original_name, ^raw))
    end
  end

  defp filter_unwatched(query, _library, false), do: query

  defp filter_unwatched(query, %Library{kind: "movies"}, true) do
    finished =
      from(p in Progress.Row, where: p.item_type == "movie" and p.finished, select: p.item_id)

    where(query, [title: t], t.id not in subquery(finished))
  end

  # A show is unwatched while one of its episodes with a file isn't finished.
  defp filter_unwatched(query, %Library{kind: "shows"}, true) do
    open =
      from e in Episode,
        join: fe in "file_episodes",
        on: fe.episode_id == e.id,
        join: f in MediaFile,
        on: f.id == fe.file_id and not f.missing,
        left_join: p in Progress.Row,
        on: p.item_type == "episode" and p.item_id == e.id,
        where: is_nil(p.item_id) or not p.finished,
        select: e.show_id

    where(query, [title: t], t.id in subquery(open))
  end

  defp sort(query, %Library{kind: kind}, sort) do
    name = if kind == "movies", do: :sort_title, else: :sort_name
    added = if kind == "movies", do: :added_at, else: :last_added_at

    case sort do
      "year" -> order_by(query, [title: t], desc: t.year, asc: field(t, ^name))
      "added" -> order_by(query, [title: t], desc: field(t, ^added), desc: t.id)
      _ -> order_by(query, [title: t], asc: field(t, ^name))
    end
  end

  @doc "The genres of a library's titles, alphabetically."
  def genres(%Library{} = library) do
    titles = base(library) |> select([title: t], t.genres) |> Repo.all()
    titles |> List.flatten() |> Enum.uniq() |> Enum.sort()
  end

  # ---- One title --------------------------------------------------------------

  def get_movie(id), do: Repo.get(Movie, id) |> Repo.preload(:library)
  def get_show(id), do: Repo.get(Show, id) |> Repo.preload(:library)

  @doc "A movie's files: its versions (best first) and its extras."
  def movie_files(%Movie{id: id}) do
    files =
      Repo.all(
        from f in MediaFile, where: f.movie_id == ^id and not f.missing, preload: :subtitles
      )

    {main, extras} = Enum.split_with(files, &(&1.role == "movie"))
    %{versions: group_versions(main), extras: sort_extras(extras)}
  end

  @doc """
  The files of one video grouped into its versions, best first. A whole
  file is a version; the parts of a video split over several files (they
  share `part_group`) are one, which stands as its first part with every
  part, in order, in `parts`.
  """
  def group_versions(files) do
    {split, whole} = Enum.split_with(files, &(&1.part_group != nil))

    leads =
      split
      |> Enum.group_by(& &1.part_group)
      |> Enum.map(fn {_group, parts} ->
        [first | _] = parts = Enum.sort_by(parts, &{&1.part_number || 0, &1.path})
        %{first | parts: parts}
      end)

    best_first(whole ++ leads)
  end

  @doc """
  Versions of one video, best first: those without an edition (an
  alternate cut plays when it's picked), then the highest resolution, then
  by path.
  """
  def best_first(files),
    do: Enum.sort_by(files, &{Map.get(&1, :edition) != nil, -(&1.height || 0), &1.path})

  @doc """
  The versions (`group_versions/1`) of some files of a title, with every
  part of a split video even when only some of its parts were given.
  """
  def complete_versions(files) do
    groups = files |> Enum.map(& &1.part_group) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    parts =
      if groups == [],
        do: [],
        else: Repo.all(from f in MediaFile, where: f.part_group in ^groups and not f.missing)

    (files ++ parts) |> Enum.uniq_by(& &1.id) |> group_versions()
  end

  @doc "The files of a version, in order: its parts, or the file itself."
  def version_parts(%{parts: [_ | _] = parts}), do: parts
  def version_parts(file), do: [file]

  @doc """
  The one of `versions` with the id `id` (an integer or a URL parameter),
  or the best one when there's no such version.
  """
  def pick_version(versions, id) do
    id = to_string(id)
    Enum.find(versions, List.first(versions), &(to_string(&1.id) == id))
  end

  @doc """
  A show's seasons (regular ones first, specials last), each with all its
  episodes and the best file of each episode (or nil). `versions` is
  `episode_versions/1`, when it's already loaded.
  """
  def seasons(%Show{} = show, versions \\ nil) do
    versions = versions || episode_versions(show)
    seasons = Repo.all(from s in Season, where: s.show_id == ^show.id, order_by: s.season_number)

    episodes =
      Repo.all(
        from e in Episode,
          where: e.show_id == ^show.id,
          order_by: [e.season_number, e.episode_number]
      )

    by_season = Enum.group_by(episodes, & &1.season_number)

    seasons
    |> Enum.sort_by(&{&1.season_number == 0, &1.season_number})
    |> Enum.map(fn season ->
      %{
        season: season,
        episodes:
          Enum.map(
            Map.get(by_season, season.season_number, []),
            &{&1, List.first(Map.get(versions, &1.id, []))}
          )
      }
    end)
    |> Enum.reject(&(&1.episodes == []))
  end

  @doc """
  The files of a show's episodes, by episode id: every version of each,
  best first, with the episodes each file holds.
  """
  def episode_versions(%Show{id: show_id}) do
    pairs =
      Repo.all(
        from f in MediaFile,
          join: fe in "file_episodes",
          on: fe.file_id == f.id,
          where: f.show_id == ^show_id and not f.missing,
          select: {fe.episode_id, f}
      )

    loaded =
      pairs
      |> Enum.map(&elem(&1, 1))
      |> Enum.uniq_by(& &1.id)
      |> Repo.preload(:episodes)
      |> Map.new(&{&1.id, &1})

    pairs
    |> Enum.group_by(&elem(&1, 0), &loaded[elem(&1, 1).id])
    |> Map.new(fn {episode_id, files} -> {episode_id, group_versions(files)} end)
  end

  @doc "A show's extras, show-wide first, then by season."
  def show_extras(%Show{id: id}) do
    Repo.all(from f in MediaFile, where: f.show_id == ^id and f.role == "extra" and not f.missing)
    |> Enum.sort_by(&{&1.season_number || -1, extra_order(&1.extra_kind), &1.title})
  end

  defp sort_extras(extras), do: Enum.sort_by(extras, &{extra_order(&1.extra_kind), &1.title})

  @extra_order ~w(trailer featurette behind_the_scenes deleted interview scene short other sample)
  defp extra_order(kind), do: Enum.find_index(@extra_order, &(&1 == kind)) || 99

  @doc "Sets a show's type (see `Cinema.Catalog.ShowKind`)."
  def set_show_kind(%Show{} = show, kind) do
    if Cinema.Catalog.ShowKind.valid?(kind) do
      result = show |> Ecto.Changeset.change(kind: kind) |> Repo.update()
      Phoenix.PubSub.broadcast(Cinema.PubSub, "library", :library_changed)
      result
    else
      {:error, "Unknown type."}
    end
  end

  @doc "A show's seasons, without episodes (Specials last)."
  def season_list(%Show{id: show_id}),
    do:
      Repo.all(from s in Season, where: s.show_id == ^show_id)
      |> Enum.sort_by(&{&1.season_number == 0, &1.season_number})

  def get_file(id), do: Repo.get(MediaFile, id) |> Repo.preload([:library, :subtitles, :episodes])

  def episode(show_id, season, number),
    do: Repo.get_by(Episode, show_id: show_id, season_number: season, episode_number: number)
end
