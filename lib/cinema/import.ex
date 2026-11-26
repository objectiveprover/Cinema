defmodule Cinema.Import do
  @moduledoc """
  Importing from the inboxes: what's waiting, what needs the user, and the
  user's answers (a match chosen by hand, a decision about a duplicate).
  The work itself is `Cinema.Import.Run`, run by `Cinema.Import.Job`.
  """
  import Ecto.Query
  alias Cinema.{Match, Repo, TMDB}
  alias Cinema.Import.{Item, Job}

  @active ~w(waiting processing)

  def get!(id), do: Item |> Repo.get!(id) |> Repo.preload(:library)

  @doc "Releases waiting for the user, oldest first."
  def held do
    Repo.all(
      from i in Item, where: i.status in ^Item.held(), order_by: i.inserted_at, preload: :library
    )
  end

  @doc "Releases waiting to be imported or being imported."
  def active,
    do:
      Repo.all(
        from i in Item, where: i.status in @active, order_by: i.inserted_at, preload: :library
      )

  @doc "Finished imports, newest first."
  def recent(limit \\ 30) do
    Repo.all(
      from i in Item,
        where: i.status in ~w(done discarded),
        order_by: [desc: i.updated_at, desc: i.id],
        limit: ^limit,
        preload: :library
    )
  end

  @doc """
  Queues the release `name` in `library`'s inbox, which has the files
  fingerprinted by `fingerprint`. An earlier attempt that is still waiting
  for the user is reused, keeping the matches chosen by hand.
  """
  def enqueue_release(library, name, fingerprint) do
    item =
      Repo.one(
        from i in Item,
          where:
            i.library_id == ^library.id and i.inbox_path == ^name and
              i.status not in ~w(done discarded),
          order_by: [desc: i.id],
          limit: 1
      )

    item =
      case item do
        nil ->
          Repo.insert!(%Item{
            library_id: library.id,
            inbox_path: name,
            fingerprint: fingerprint,
            status: "waiting"
          })

        item ->
          item
          |> Ecto.Changeset.change(fingerprint: fingerprint, status: "waiting", message: nil)
          |> Repo.update!()
      end

    enqueue(item)
  end

  @doc "Whether the release is already known in this state (nothing to do)."
  def known?(library, name, fingerprint) do
    Repo.exists?(
      from i in Item,
        where:
          i.library_id == ^library.id and i.inbox_path == ^name and
            (i.status in @active or (i.fingerprint == ^fingerprint and i.status != "discarded"))
    )
  end

  @doc "Items waiting for the user whose release has left the inbox."
  def forget_missing(present) do
    for item <- Repo.all(from i in Item, where: i.status in ^Item.held(), preload: :library),
        not MapSet.member?(present, {item.library_id, item.inbox_path}) do
      item
      |> Ecto.Changeset.change(status: "discarded", message: "It's no longer in the inbox.")
      |> Repo.update!()
    end
  end

  defp enqueue(%Item{} = item) do
    {:ok, _} = Oban.insert(Job.new(%{item_id: item.id}))
    Phoenix.PubSub.broadcast(Cinema.PubSub, "imports", {:import, item.id, item.status})
    {:ok, item}
  end

  @doc "Tries a held release again as it is."
  def retry(%Item{} = item), do: restart(item, %{})

  @doc """
  Records the title (and for shows the season and episodes) chosen for a
  video, then tries the release again. `choice` has "tmdb_id" and, for
  shows, "season" and "episodes" (a list, or text like "3" or "3-4").

  A video marked as an extra has "tmdb_id", "extra" (its kind), "title"
  and, for shows, "season" (none: the whole show).
  """
  def choose(%Item{} = item, path, choice) do
    restart(item, %{manual: Map.put(item.manual, path, normalize_choice(choice))})
  end

  @doc """
  Records the video a subtitle belongs to, then tries the release again:
  `%{"video" => path}` for a video of the release, `%{"file_id" => id}` for
  a file already in the library.
  """
  def choose_subtitle(%Item{} = item, path, %{"video" => video}) when is_binary(video),
    do: restart(item, %{manual: Map.put(item.manual, path, %{"video" => video})})

  def choose_subtitle(%Item{} = item, path, %{"file_id" => id}) do
    case integer(id) do
      nil -> {:error, :invalid}
      id -> restart(item, %{manual: Map.put(item.manual, path, %{"file_id" => id})})
    end
  end

  @doc "Uses one show for every video of a TV release not matched yet."
  def choose_show(%Item{} = item, tmdb_id) do
    manual =
      item.files
      |> Enum.reject(&(&1["status"] == "matched"))
      |> Enum.reduce(item.manual, fn file, acc ->
        Map.update(acc, file["path"], %{"tmdb_id" => tmdb_id}, &Map.put(&1, "tmdb_id", tmdb_id))
      end)

    restart(item, %{manual: manual})
  end

  @extra_kinds Cinema.Naming.extra_kinds() -- ["sample"]

  @doc "The kinds a video can be marked as, when it's an extra."
  def extra_kinds, do: @extra_kinds

  defp normalize_choice(choice) do
    choice
    |> Map.take(~w(tmdb_id season episodes extra title))
    |> Enum.flat_map(fn
      {"extra", kind} ->
        if kind in @extra_kinds, do: [{"extra", kind}], else: []

      {"title", title} ->
        case Cinema.Naming.sanitize(to_string(title)) do
          "" -> []
          title -> [{"title", title}]
        end

      {"episodes", value} ->
        case episodes(value) do
          [] -> []
          list -> [{"episodes", list}]
        end

      {key, value} ->
        case integer(value) do
          nil -> []
          n -> [{key, n}]
        end
    end)
    |> Map.new()
  end

  defp episodes(list) when is_list(list), do: Enum.flat_map(list, &List.wrap(integer(&1)))

  defp episodes(text) when is_binary(text) do
    case Regex.run(~r/^\s*(\d+)\s*(?:-\s*(\d+))?\s*$/, text) do
      [_, a] -> [String.to_integer(a)]
      [_, a, b] -> Enum.to_list(String.to_integer(a)..String.to_integer(b))
      nil -> []
    end
  end

  defp episodes(_), do: []

  defp integer(n) when is_integer(n), do: n

  defp integer(text) when is_binary(text) do
    case Integer.parse(String.trim(text)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer(_), do: nil

  @doc """
  The name of the title `tmdb_id` in `library`: from the catalogue, or else
  from TMDB (stored responses first).
  """
  def title_name(%{kind: kind} = library, tmdb_id) do
    schema = if kind == "shows", do: Cinema.Catalog.Show, else: Cinema.Catalog.Movie

    case Repo.get_by(schema, library_id: library.id, tmdb_id: tmdb_id) do
      %{name: name} when is_binary(name) -> name
      %{title: title} when is_binary(title) -> title
      nil -> stored_title_name(kind, tmdb_id)
    end
  end

  defp stored_title_name("shows", id) do
    case TMDB.tv(id) do
      {:ok, d} -> Cinema.Naming.display_title(d["original_name"], d["name"])
      _ -> nil
    end
  end

  defp stored_title_name(_, id) do
    case TMDB.movie(id) do
      {:ok, d} -> Cinema.Naming.display_title(d["original_title"], d["title"])
      _ -> nil
    end
  end

  @doc "The catalogued show `tmdb_id` in `library`, if any."
  def show(library, tmdb_id),
    do: Repo.get_by(Cinema.Catalog.Show, library_id: library.id, tmdb_id: tmdb_id)

  @doc "For a release held as a duplicate: `replace`, `keep_both` or `discard`."
  def decide(%Item{status: "duplicate"} = item, decision)
      when decision in ~w(replace keep_both discard),
      do: restart(item, %{decision: decision})

  defp restart(item, changes) do
    item
    |> Ecto.Changeset.change(Map.merge(%{status: "waiting", message: nil}, changes))
    |> Repo.update!()
    |> enqueue()
  end

  @doc "Searches TMDB (stored searches first) for the user to pick a title."
  def search(kind, query, year \\ nil)
  def search(_kind, query, _year) when query in [nil, ""], do: {:ok, []}

  def search(kind, query, year) do
    result =
      if kind == "shows", do: TMDB.search_tv(query, year), else: TMDB.search_movie(query, year)

    case result do
      {:ok, %{"results" => results}} ->
        {:ok, results |> Enum.map(&Match.candidate/1) |> Match.rank(query, year)}

      error ->
        Cinema.Import.Run.tmdb_error(error)
    end
  end

  @doc "Looks at the inboxes now."
  def scan_now, do: Cinema.Import.Scanner.check()
end
