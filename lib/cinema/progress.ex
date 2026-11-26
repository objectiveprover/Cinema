defmodule Cinema.Progress do
  @moduledoc """
  How far each movie and episode has been watched (one household, so one
  progress per item), and what follows from it: what to continue, what to
  watch next, what to recommend.

  * A title is **started** once a minute of it has been watched.
  * It is **finished** when it plays to the end, or when what's left is at
    most 5% of it (the end credits).
  """
  import Ecto.Query
  alias Cinema.Repo
  alias Cinema.Catalog.{Episode, MediaFile, Movie, Show}

  defmodule Row do
    @moduledoc false
    use Ecto.Schema

    @primary_key false
    schema "watch_progress" do
      field :item_type, :string, primary_key: true
      field :item_id, :integer, primary_key: true
      field :position, :float, default: 0.0
      field :duration, :float
      field :finished, :boolean, default: false
      field :updated_at, :utc_datetime
    end
  end

  @started_after 60.0
  @credits_share 0.05

  @doc "Whether `position` of `duration` counts as finished (pure)."
  def finished?(_position, nil), do: false
  def finished?(position, duration), do: duration - position <= duration * @credits_share

  @doc "Whether a progress row counts as started but not finished."
  def in_progress?(%Row{finished: false, position: p}), do: p >= @started_after
  def in_progress?(_), do: false

  @doc "The fraction watched, for progress bars."
  def fraction(%Row{finished: true}), do: 1.0
  def fraction(%Row{position: p, duration: d}) when is_number(d) and d > 0, do: min(p / d, 1.0)
  def fraction(_), do: 0.0

  @doc "Progress rows by item id, for `type` (`\"movie\"` or `\"episode\"`)."
  def for_items(_type, []), do: %{}

  def for_items(type, ids) do
    Repo.all(from p in Row, where: p.item_type == ^type and p.item_id in ^ids)
    |> Map.new(&{&1.item_id, &1})
  end

  def get(type, id), do: Repo.get_by(Row, item_type: type, item_id: id)

  @doc """
  Records the position of an item being played. `ended?` is true when
  playback reached the end. Nothing is recorded before the title has
  really started, so a mistaken click doesn't count.
  """
  def record(type, id, position, duration, ended? \\ false) when type in ~w(movie episode) do
    cond do
      ended? or finished?(position, duration) ->
        put(type, id, %{position: 0.0, duration: duration, finished: true})

      position >= @started_after ->
        put(type, id, %{position: position, duration: duration, finished: false})

      true ->
        :ok
    end
  end

  @doc "Marks items watched (or not watched: their progress is forgotten)."
  def set_watched(type, ids, true) do
    Repo.transaction(fn ->
      Enum.each(ids, &upsert(type, &1, %{position: 0.0, finished: true}))
    end)

    broadcast()
  end

  def set_watched(type, ids, false) do
    Repo.delete_all(from p in Row, where: p.item_type == ^type and p.item_id in ^ids)
    broadcast()
  end

  defp put(type, id, attrs) do
    upsert(type, id, attrs)
    broadcast()
  end

  defp upsert(type, id, attrs) do
    row = struct(Row, Map.merge(%{item_type: type, item_id: id, updated_at: now()}, attrs))

    Repo.insert!(row,
      on_conflict: {:replace, [:position, :duration, :finished, :updated_at]},
      conflict_target: [:item_type, :item_id]
    )
  end

  defp broadcast, do: Phoenix.PubSub.broadcast(Cinema.PubSub, "progress", :progress_changed)
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # ---- What to watch ----------------------------------------------------------

  @doc """
  The episode a show page opens on: the one in progress, else the one after
  the last finished, else the first (regular episodes before specials).
  Only episodes with a file count.
  """
  def next_episode(%Show{id: show_id}) do
    episodes = playable_episodes(show_id)
    progress = for_items("episode", Enum.map(episodes, & &1.id))
    pick_next(episodes, progress)
  end

  @doc false
  def pick_next([], _progress), do: nil

  def pick_next(episodes, progress) do
    ordered =
      Enum.sort_by(episodes, &{&1.season_number == 0, &1.season_number, &1.episode_number})

    touched = Enum.filter(ordered, &Map.has_key?(progress, &1.id))
    last = Enum.max_by(touched, &DateTime.to_unix(progress[&1.id].updated_at), fn -> nil end)

    cond do
      last == nil -> hd(ordered)
      in_progress?(progress[last.id]) -> last
      true -> after_last(ordered, last, progress) || hd(ordered)
    end
  end

  # The first unfinished episode after `last`.
  defp after_last(ordered, last, progress) do
    ordered
    |> Enum.drop_while(&(&1.id != last.id))
    |> Enum.drop(1)
    |> Enum.find(&(not match?(%Row{finished: true}, progress[&1.id])))
  end

  @doc "Episodes of a show that have a file, in order."
  def playable_episodes(show_id) do
    Repo.all(
      from e in Episode,
        join: fe in "file_episodes",
        on: fe.episode_id == e.id,
        join: f in MediaFile,
        on: f.id == fe.file_id and not f.missing,
        where: e.show_id == ^show_id,
        distinct: true,
        order_by: [e.season_number, e.episode_number]
    )
  end

  @doc """
  Shows to continue, most recently watched first: each with the episode to
  play (in progress, or the next one) and its progress row (or nil).
  """
  def continue_watching(limit \\ 6) do
    recent =
      Repo.all(
        from p in Row,
          join: e in Episode,
          on: e.id == p.item_id,
          where: p.item_type == "episode",
          group_by: e.show_id,
          select: {e.show_id, max(p.updated_at)},
          order_by: [desc: max(p.updated_at)],
          limit: ^(limit * 3)
      )

    recent
    |> Enum.flat_map(fn {show_id, _} ->
      episodes = playable_episodes(show_id)
      progress = for_items("episode", Enum.map(episodes, & &1.id))

      case continue_with(episodes, progress) do
        nil ->
          []

        episode ->
          [%{show: Repo.get!(Show, show_id), episode: episode, progress: progress[episode.id]}]
      end
    end)
    |> Enum.take(limit)
  end

  # Like pick_next, but a show with nothing left to watch is skipped.
  defp continue_with(episodes, progress) do
    case pick_next(episodes, progress) do
      nil -> nil
      %{id: id} = episode -> if match?(%Row{finished: true}, progress[id]), do: nil, else: episode
    end
  end

  @doc """
  Movies to watch: the most recent unfinished one first, then unwatched
  movies, mixing ones in genres finished recently with recently added
  ones. The order holds for the day.
  """
  def recommended_movies(limit \\ 8) do
    unfinished =
      Repo.one(
        from m in Movie,
          join: p in Row,
          on: p.item_type == "movie" and p.item_id == m.id,
          where: not p.finished and p.position >= @started_after,
          where: m.id in subquery(movies_with_files()),
          order_by: [desc: p.updated_at],
          limit: 1,
          select: {m, p}
      )

    unwatched =
      Repo.all(
        from m in Movie,
          left_join: p in Row,
          on: p.item_type == "movie" and p.item_id == m.id,
          where: is_nil(p.item_id),
          where: m.id in subquery(movies_with_files()),
          order_by: [desc: m.added_at]
      )

    picks =
      mix(unwatched, favourite_genres(), Date.utc_today(), limit - if(unfinished, do: 1, else: 0))

    case unfinished do
      nil ->
        Enum.map(picks, &%{movie: &1, progress: nil})

      {movie, progress} ->
        [%{movie: movie, progress: progress} | Enum.map(picks, &%{movie: &1, progress: nil})]
    end
  end

  defp movies_with_files,
    do: from(f in MediaFile, where: f.role == "movie" and not f.missing, select: f.movie_id)

  defp favourite_genres do
    Repo.all(
      from m in Movie,
        join: p in Row,
        on: p.item_type == "movie" and p.item_id == m.id and p.finished,
        order_by: [desc: p.updated_at],
        limit: 10,
        select: m.genres
    )
    |> List.flatten()
    |> Enum.frequencies()
  end

  @doc """
  Alternates movies matching the favourite genres with the newest ones, each
  list shuffled by `date` so the choice changes daily but not on reload (pure).
  """
  def mix(movies, genres, date, limit) do
    seed = :erlang.phash2({date, :cinema})

    {liked, others} =
      Enum.split_with(movies, fn m -> Enum.any?(m.genres, &Map.has_key?(genres, &1)) end)

    newest = Enum.take(others, max(limit, 4))

    shuffle(liked, seed)
    |> interleave(shuffle(newest, seed + 1))
    |> Enum.uniq_by(& &1.id)
    |> Kernel.++(shuffle(others -- newest, seed + 2))
    |> Enum.take(limit)
  end

  defp shuffle(list, seed), do: Enum.sort_by(list, &:erlang.phash2({seed, &1.id}))

  defp interleave([a | as], [b | bs]), do: [a, b | interleave(as, bs)]
  defp interleave(as, []), do: as
  defp interleave([], bs), do: bs
end
