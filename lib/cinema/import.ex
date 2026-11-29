defmodule Cinema.Import do
  @moduledoc """
  Importing from the inboxes: what's waiting, what needs the user, and the
  user's answers (a match chosen by hand, a decision about a duplicate).
  The work itself is `Cinema.Import.Run`, run by `Cinema.Import.Job`.
  """
  import Ecto.Query
  alias Cinema.{Catalog, Match, Parse, Repo, TMDB}
  alias Cinema.Catalog.{SeasonSource, ShowKind}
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

  @doc """
  Finished imports, newest first, each as `{item, titles}`: the movies and
  shows it went into that are still in the catalog.
  """
  def recent(limit \\ 30) do
    items =
      Repo.all(
        from i in Item,
          where: i.status in ~w(done discarded),
          order_by: [desc: i.updated_at, desc: i.id],
          limit: ^limit,
          preload: :library
      )

    titles = items |> Enum.flat_map(&title_refs/1) |> Catalog.by_refs()

    Enum.map(items, fn item ->
      case item |> title_refs() |> Enum.flat_map(&List.wrap(titles[&1])) do
        [] -> {item, guessed_title(item)}
        found -> {item, found}
      end
    end)
  end

  # Imports of subtitles alone didn't always record the title they went
  # into. For those, the title the release's name points to, when exactly
  # one in the library has that name (and year, if the name has one).
  defp guessed_title(%Item{status: "done", result: %{"videos" => 0}} = item) do
    path = item.inbox_path
    guess = Parse.guess(if Parse.subtitle?(path), do: [path], else: [path, ""])

    case guess.title && Catalog.named(item.library, guess.title, guess.year) do
      [title] -> [title]
      _ -> []
    end
  end

  defp guessed_title(_item), do: []

  defp title_refs(%Item{result: %{"titles" => titles}}),
    do: for(%{"type" => type, "id" => id} <- titles, uniq: true, do: {type, id})

  defp title_refs(_), do: []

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

  A video of an episode (or movie) that already has a file says how it
  joins it (see `Cinema.Import.Conflicts`): "as" (`part`, `quality`,
  `alternate` or `replace`), "of" (`file:<id>` or `video:<path>`), "part"
  (its place among the parts) and "edition" (an alternate version's name).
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
    paths = for file <- item.files, file["status"] != "matched", do: file["path"]
    choose_show(item, paths, tmdb_id)
  end

  @doc "Uses the show `tmdb_id` for the videos at `paths` of a TV release, then tries it again."
  def choose_show(%Item{} = item, paths, tmdb_id) do
    manual =
      Enum.reduce(paths, item.manual, fn path, acc ->
        Map.update(
          acc,
          path,
          %{"tmdb_id" => tmdb_id},
          &(&1 |> Map.delete("unmatched") |> Map.put("tmdb_id", tmdb_id))
        )
      end)

    restart(item, %{manual: manual})
  end

  @doc """
  Takes back the matches of the videos at `paths` of a held release, then
  tries it again: they wait, unmatched, until they're matched by hand (see
  `choose/3` and `choose_show/3`), however clearly their names say it. A
  TV video keeps its show and season, so only its episode is picked again.
  """
  def unmatch(%Item{} = item, paths) do
    manual =
      Map.merge(item.manual, Map.new(paths, &{&1, unmatched_choice(item, &1)}))

    restart(item, %{manual: manual})
  end

  defp unmatched_choice(%Item{library: %{kind: "shows"}} = item, path) do
    file = Enum.find(item.files, %{}, &(&1["path"] == path))

    file
    |> Map.take(~w(tmdb_id season))
    |> Map.reject(fn {_, v} -> is_nil(v) end)
    |> Map.put("unmatched", true)
  end

  defp unmatched_choice(_item, _path), do: %{"unmatched" => true}

  @doc """
  Moves videos of a TV release to other seasons of the show `tmdb_id`
  (`moves` is `%{path => season}`); each keeps its episode number. Then
  tries the release again.
  """
  def move_to_seasons(%Item{} = item, moves, tmdb_id) do
    manual =
      Enum.reduce(moves, item.manual, fn {path, season}, acc ->
        choice = %{"tmdb_id" => tmdb_id, "season" => season}

        Map.update(acc, path, choice, fn old ->
          old |> Map.drop(~w(extra title unmatched)) |> Map.merge(choice)
        end)
      end)

    restart(item, %{manual: manual})
  end

  @extra_kinds Cinema.Naming.extra_kinds() -- ["sample"]
  @joins ~w(part quality alternate replace)

  @doc "The kinds a video can be marked as, when it's an extra."
  def extra_kinds, do: @extra_kinds

  defp normalize_choice(choice) do
    choice
    |> Map.take(~w(tmdb_id season episodes extra title as of part edition))
    |> Enum.flat_map(fn
      {"extra", kind} ->
        if kind in @extra_kinds, do: [{"extra", kind}], else: []

      {key, text} when key in ~w(title edition) ->
        case Cinema.Naming.sanitize(to_string(text)) do
          "" -> []
          text -> [{key, text}]
        end

      {"as", as} ->
        if as in @joins, do: [{"as", as}], else: []

      {"of", ref} ->
        if is_binary(ref) and Regex.match?(~r/^(file:\d+|video:.+)$/, ref),
          do: [{"of", ref}],
          else: []

      {"part", n} ->
        case integer(n) do
          n when is_integer(n) and n > 0 -> [{"part", n}]
          _ -> []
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

  @doc "The TMDB id of `library`'s show named `title` (normalized), if it has one."
  def show_id_by_title(library_id, title) do
    sort_name = Match.normalize(title)

    Repo.one(
      from s in Cinema.Catalog.Show,
        where: s.library_id == ^library_id and s.sort_name == ^sort_name,
        select: s.tmdb_id,
        limit: 1
    )
  end

  @doc "The catalogued show `tmdb_id` in `library`, if any."
  def show(library, tmdb_id),
    do: Repo.get_by(Cinema.Catalog.Show, library_id: library.id, tmdb_id: tmdb_id)

  @doc """
  The files a video of a held release meets as the episode `number` of
  `season` (or as its movie, in a movie library: no season or number): the
  library's versions of it, then the release's other videos of it. Each is
  `%{"ref", "in", "path", "label", "parts"}`, as `Cinema.Import.Run` lists
  a conflict's.
  """
  def meets(%Item{} = item, file, season \\ nil, number \\ nil) do
    item = Repo.preload(item, :library)
    tmdb_id = file["tmdb_id"]

    {files, same?} =
      case item.library.kind do
        "shows" ->
          with %Cinema.Catalog.Show{} = show <- show(item.library, tmdb_id),
               true <- is_integer(number),
               [_ | _] = episodes <- Cinema.Catalog.Store.episodes(show, season, [number]) do
            {Cinema.Import.Shows.existing(%{episodes: episodes}),
             &(&1["season"] == season and number in (&1["episodes"] || []))}
          else
            _ -> {[], fn _ -> false end}
          end

        "movies" ->
          case Repo.get_by(Cinema.Catalog.Movie, library_id: item.library_id, tmdb_id: tmdb_id) do
            nil -> {[], fn _ -> true end}
            movie -> {Cinema.Import.Movies.existing(%{movie: movie}), fn _ -> true end}
          end
      end

    # Other videos of the release already joining a file as its parts.
    joining = fn ref ->
      Enum.count(item.manual, fn {path, c} ->
        path != file["path"] and c["as"] == "part" and c["of"] == ref
      end)
    end

    library =
      for version <- Catalog.complete_versions(files),
          ref = "file:#{version.id}",
          do: %{
            "ref" => ref,
            "in" => "library",
            "path" => version.path,
            "label" => Cinema.Import.Run.file_label(version),
            "parts" => length(Catalog.version_parts(version)) + joining.(ref)
          }

    release =
      for f <- item.files,
          f["type"] in [nil, "video"],
          f["path"] != file["path"],
          f["tmdb_id"] == tmdb_id,
          f["status"] in ~w(matched conflict duplicate),
          !f["extra"],
          same?.(f),
          ref = "video:" <> f["path"],
          do: %{
            "ref" => ref,
            "in" => "release",
            "path" => f["path"],
            "label" => f["label"],
            "parts" => 1 + joining.(ref)
          }

    library ++ release
  end

  @doc """
  Sets the type of the show `tmdb_id` (see `Cinema.Catalog.ShowKind`),
  cataloguing it first if the library doesn't have it yet.
  """
  def set_show_kind(library, tmdb_id, kind) do
    with true <- ShowKind.valid?(kind) || {:error, "Unknown type."},
         {:ok, show} <- ensure_show(library, tmdb_id) do
      Cinema.Catalog.set_show_kind(show, kind)
    end
  end

  @doc """
  Takes season `season` of the show `tmdb_id` (in `library`) from season
  `source_season` of the TMDB show `source_id`. The season's videos,
  `files` (`[{item, [path]}]`), are matched to the show `tmdb_id` (even
  if one was chosen by hand before) and their releases tried again.
  """
  def set_season_source(library, tmdb_id, season, source_id, source_season, files) do
    with {:ok, show} <- ensure_show(library, tmdb_id),
         {:ok, details} <- TMDB.tv(source_id) do
      source_name = Cinema.Naming.display_title(details["original_name"], details["name"])
      name = SeasonSource.season_name(show.name, source_name)
      {:ok, _} = SeasonSource.put(show, season, source_id, source_season, name)
      Enum.each(files, fn {item, paths} -> choose_show(get!(item.id), paths, tmdb_id) end)
      {:ok, show}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  @doc "The regular seasons of the TMDB show `tmdb_id`: `%{number, name, episode_count, year}`."
  def tmdb_seasons(tmdb_id) do
    case TMDB.tv(tmdb_id) do
      {:ok, details} ->
        {:ok,
         for %{"season_number" => n} = s <- details["seasons"] || [], n > 0 do
           %{
             number: n,
             name: s["name"],
             episode_count: s["episode_count"],
             year: s["air_date"] && String.slice(s["air_date"], 0, 4)
           }
         end}

      error ->
        Cinema.Import.Run.tmdb_error(error)
    end
  end

  defp ensure_show(library, tmdb_id) do
    case show(library, tmdb_id) do
      nil -> Cinema.Import.Shows.catalogue(library, tmdb_id)
      show -> {:ok, show}
    end
  end

  @doc "For a release held as a duplicate: `replace`, `keep_both` or `discard`."
  def decide(%Item{status: "duplicate"} = item, decision)
      when decision in ~w(replace keep_both discard),
      do: restart(item, %{decision: decision})

  @doc """
  Moves a held release into another library's inbox, for one dropped in
  the wrong one (a movie in a TV library's), and imports it there at once.
  Here it's discarded. Returns the new item.
  """
  def move_to_library(%Item{} = item, %Cinema.Libraries.Library{} = target) do
    item = Repo.preload(item, :library)

    cond do
      item.status not in Item.held() ->
        {:error, "Only a release waiting for you can be moved."}

      item.library_id == target.id ->
        {:error, "It's already in #{target.name}."}

      true ->
        inbox = Cinema.Libraries.inbox(target)
        from = Path.join(Cinema.Libraries.inbox(item.library), item.inbox_path)
        to = Cinema.FS.free_path(inbox, item.inbox_path)

        case Cinema.FS.move_any(from, to) do
          :ok ->
            item
            |> Ecto.Changeset.change(
              status: "discarded",
              message: "Moved to the #{target.name} inbox."
            )
            |> Repo.update!()

            files = Cinema.Import.Release.files(to, inbox)
            enqueue_release(target, Path.basename(to), Cinema.Import.Release.fingerprint(files))

          {:error, reason} ->
            {:error, "Couldn't move it to the #{target.name} inbox: #{inspect(reason)}"}
        end
    end
  end

  defp restart(item, changes) do
    item
    |> Ecto.Changeset.change(Map.merge(%{status: "waiting", message: nil}, changes))
    |> Repo.update!()
    |> enqueue()
  end

  @doc """
  Searches TMDB for the user to pick a title, best first. `year` is a
  number or the text of a Year field (anything but a plausible year is
  ignored). A stored search that found nothing is asked again, and a year
  that hides everything is dropped (it still ranks).
  """
  def search(kind, query, year \\ nil)
  def search(_kind, query, _year) when query in [nil, ""], do: {:ok, []}

  def search(kind, query, year) do
    year = parse_year(year)

    with {:ok, results} <- tmdb_search(kind, query, year, refetch_if: &empty_results?/1),
         do: {:ok, results |> Enum.map(&Match.candidate/1) |> Match.rank_search(query, year)}
  end

  @doc """
  The raw results of a TMDB search for movies or shows (`kind`), stored
  searches first; when `year` filters out everything, all years. Errors
  come as a message for the user.
  """
  def tmdb_search(kind, query, year, opts \\ []) do
    request = if kind == "shows", do: &TMDB.search_tv/3, else: &TMDB.search_movie/3

    case request.(query, year, opts) do
      {:ok, %{"results" => []}} when year != nil -> tmdb_search(kind, query, nil, opts)
      {:ok, %{"results" => results}} -> {:ok, results}
      error -> Cinema.Import.Run.tmdb_error(error)
    end
  end

  defp empty_results?(result), do: match?({:ok, %{"results" => []}}, result)

  defp parse_year(year) when is_integer(year) and year in 1880..2100, do: year

  defp parse_year(text) when is_binary(text) do
    case Integer.parse(String.trim(text)) do
      {year, ""} -> parse_year(year)
      _ -> nil
    end
  end

  defp parse_year(_), do: nil

  @doc "Looks at the inboxes now."
  def scan_now, do: Cinema.Import.Scanner.check()
end
