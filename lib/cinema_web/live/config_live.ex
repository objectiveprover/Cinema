defmodule CinemaWeb.ConfigLive do
  @moduledoc """
  The Config page: imports waiting for the user, libraries, settings and the
  service's status, one tab each.
  """
  use CinemaWeb, :live_view

  alias Cinema.{Catalog, Config, Import, Libraries, Paths, Settings, Trash}
  alias Cinema.Catalog.{Movie, Show, ShowKind, Store}
  alias Cinema.Import.{Attention, Item}
  alias Cinema.Libraries.Library

  @tabs [
    import: "Import",
    libraries: "Libraries",
    trash: "Trash",
    settings: "Settings",
    status: "Status"
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      for topic <- ~w(imports settings library trash),
          do: Phoenix.PubSub.subscribe(Cinema.PubSub, topic)
    end

    {:ok,
     assign(socket,
       page_title: "Config",
       tabs: @tabs,
       searches: %{},
       renaming: nil,
       modal: nil,
       expanded: MapSet.new(),
       rerunning: MapSet.new()
     )}
  end

  @impl true
  def handle_params(params, _url, socket) do
    tab =
      Enum.find_value(@tabs, :import, fn {key, _} ->
        if Atom.to_string(key) == params["tab"], do: key
      end)

    {:noreply, socket |> assign(:tab, tab) |> load(tab)}
  end

  defp load(socket, :import) do
    active = Import.active()
    {held, rerunning} = keep_rerunning(Import.held(), socket.assigns[:held] || [], active)
    {tv, releases} = Enum.split_with(held, &series_item?/1)
    series = series(tv)

    assign(socket,
      held: held,
      rerunning: rerunning,
      series: series,
      releases: releases,
      expanded: keep_open(socket.assigns.expanded, socket.assigns[:series] || [], series),
      movie_libraries: Enum.filter(Libraries.list(), &(&1.kind == "movies")),
      active: Enum.reject(active, &MapSet.member?(rerunning, &1.id)),
      recent: Import.recent()
    )
  end

  defp load(socket, :libraries) do
    libraries = Libraries.list()

    socket
    |> assign(libraries: libraries, new_library: to_form(Libraries.change()))
    |> assign_async(:library_usage, fn ->
      {:ok, %{library_usage: Map.new(libraries, &{&1.id, Cinema.FS.usage(Libraries.dir(&1))})}}
    end)
  end

  defp load(socket, :trash),
    do: assign(socket, trash: Trash.list(), trash_days: Settings.get(:trash_days))

  defp load(socket, :settings),
    do: assign(socket, settings: to_form(Settings.change(), as: :settings))

  defp load(socket, :status) do
    socket
    |> assign(status: status())
    |> assign_async(:storage_usage, fn -> {:ok, %{storage_usage: storage_usage()}} end)
  end

  @impl true
  def handle_info({:import, _, _}, socket), do: {:noreply, refresh(socket, :import)}
  def handle_info(:library_changed, socket), do: {:noreply, refresh(socket, :import)}
  def handle_info({:settings, _}, socket), do: {:noreply, socket}
  def handle_info(:trash_changed, socket), do: {:noreply, refresh(socket, :trash)}

  defp refresh(%{assigns: %{tab: tab}} = socket, tab), do: load(socket, tab)
  defp refresh(socket, _), do: socket

  # ---- Import ---------------------------------------------------------------

  @impl true
  def handle_event("scan", _, socket) do
    Import.scan_now()
    {:noreply, put_flash(socket, :info, "Looking at the inboxes…")}
  end

  def handle_event("retry", %{"id" => id}, socket) do
    Import.retry(Import.get!(id))
    {:noreply, load(socket, :import)}
  end

  def handle_event("decide", %{"id" => id, "decision" => decision}, socket) do
    Import.decide(Import.get!(id), decision)
    {:noreply, load(socket, :import)}
  end

  def handle_event("search", %{"id" => id, "query" => query, "year" => year}, socket) do
    item = Import.get!(id)

    case typed_search(item.library.kind, query, year) do
      {:ok, search} -> {:noreply, update(socket, :searches, &Map.put(&1, item.id, search))}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("choose", %{"id" => id, "path" => path, "tmdb_id" => tmdb_id}, socket) do
    item = Import.get!(id)
    Import.choose(item, path, %{"tmdb_id" => tmdb_id})
    {:noreply, socket |> update(:searches, &Map.delete(&1, item.id)) |> load(:import)}
  end

  def handle_event("choose_show", %{"id" => id, "tmdb_id" => tmdb_id}, socket) do
    item = Import.get!(id)
    Import.choose_show(item, String.to_integer(tmdb_id))
    {:noreply, socket |> update(:searches, &Map.delete(&1, item.id)) |> load(:import)}
  end

  def handle_event("unmatch", %{"id" => id, "path" => path}, socket) do
    Import.unmatch(Import.get!(id), [path])
    {:noreply, load(socket, :import)}
  end

  def handle_event("unmatch_season", %{"series" => id, "season" => n}, socket) do
    with %{} = series <- find_series(socket, id),
         %{} = season <- Enum.find(series.seasons, &(&1.number == String.to_integer(n))),
         do:
           for(
             {item, paths} <- season |> matched_rows() |> by_item(),
             do: Import.unmatch(item, paths)
           )

    {:noreply, load(socket, :import)}
  end

  # ---- Modals: an extra, a subtitle's video, an episode

  def handle_event("open_extra", %{"id" => id, "path" => path}, socket) do
    item = Import.get!(id)
    file = held_file(item, path)
    name = Import.title_name(item.library, file["tmdb_id"])

    modal = %{
      kind: :extra,
      item: item,
      file: file,
      title_name: name,
      extra: "other",
      title: Cinema.Parse.extra_title(path, name, file["embedded_title"]),
      season: get_in(file, ["guess", "season"])
    }

    {:noreply, assign(socket, :modal, modal)}
  end

  def handle_event("open_subtitle", %{"id" => id, "path" => path}, socket) do
    item = Import.get!(id)

    {:noreply,
     assign(socket, :modal, %{kind: :subtitle, item: item, file: held_file(item, path)})}
  end

  def handle_event("open_edit", %{"id" => id, "path" => path}, socket) do
    item = Import.get!(id)
    {:noreply, assign(socket, :modal, edit_modal(item, held_file(item, path)))}
  end

  def handle_event("edit_change", params, %{assigns: %{modal: %{kind: :edit} = modal}} = socket),
    do: {:noreply, assign(socket, :modal, edit_changed(modal, params))}

  def handle_event("save_edit", params, %{assigns: %{modal: %{kind: :edit} = modal}} = socket) do
    modal = edit_changed(modal, params)

    if edit_ready?(modal) do
      Import.choose(modal.item, modal.file["path"], edit_choice(modal))
      {:noreply, socket |> assign(:modal, nil) |> load(:import)}
    else
      {:noreply, assign(socket, :modal, modal)}
    end
  end

  # A season whose videos are all matched is one row until it's opened.
  def handle_event("toggle_season", %{"key" => key}, socket) do
    expanded = socket.assigns.expanded

    {:noreply,
     assign(
       socket,
       :expanded,
       if(MapSet.member?(expanded, key),
         do: MapSet.delete(expanded, key),
         else: MapSet.put(expanded, key)
       )
     )}
  end

  def handle_event(
        "set_show_kind",
        %{"item_id" => id, "tmdb_id" => tmdb_id, "kind" => kind},
        socket
      ) do
    item = Import.get!(id)

    case Import.set_show_kind(item.library, String.to_integer(tmdb_id), kind) do
      {:ok, _} -> {:noreply, load(socket, :import)}
      {:error, message} -> {:noreply, put_flash(socket, :error, error_text(message))}
    end
  end

  # ---- A series: trying it again, finding its show, editing a season

  def handle_event("retry_series", %{"series" => id}, socket) do
    with %{} = series <- find_series(socket, id), do: Enum.each(series.items, &Import.retry/1)
    {:noreply, load(socket, :import)}
  end

  def handle_event("search_series", %{"series" => id, "query" => query, "year" => year}, socket) do
    case typed_search("shows", query, year) do
      {:ok, search} -> {:noreply, update(socket, :searches, &Map.put(&1, id, search))}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  # A release in the wrong library's inbox (a movie among the shows): moved
  # to the right one and imported there. A series moves all its releases.
  def handle_event("move_library", %{"library" => library_id} = params, socket) do
    target = Libraries.get!(library_id)

    items =
      case params do
        %{"series" => id} -> socket |> find_series(id) |> then(&((&1 && &1.items) || []))
        %{"id" => id} -> [Import.get!(id)]
      end

    errors =
      items
      |> Enum.map(&Import.move_to_library(&1, target))
      |> Enum.flat_map(fn
        {:error, message} -> [message]
        _ -> []
      end)

    socket =
      case errors do
        [] -> put_flash(socket, :info, "Moved to #{target.name}; importing it there.")
        [message | _] -> put_flash(socket, :error, message)
      end

    {:noreply, load(socket, :import)}
  end

  def handle_event("choose_series_show", %{"series" => id, "tmdb_id" => tmdb_id}, socket) do
    with %{} = series <- find_series(socket, id) do
      for {item, paths} <- series_show_files(series),
          do: Import.choose_show(item, paths, String.to_integer(tmdb_id))
    end

    {:noreply, socket |> update(:searches, &Map.delete(&1, id)) |> load(:import)}
  end

  # A season's Edit popup: the show every file of the season belongs to, or the
  # TMDB entry the season is listed as on its own.
  def handle_event("open_season_edit", %{"series" => id, "season" => n}, socket) do
    case find_series(socket, id) do
      nil ->
        {:noreply, socket}

      series ->
        n = String.to_integer(n)

        modal =
          %{
            kind: :season_edit,
            series: series,
            tmdb_id: series.tmdb_id,
            season: n,
            show_name: series.name,
            query: series.name,
            results: nil,
            error: nil,
            picked: nil,
            episodes: Enum.find(series.seasons, %{rows: []}, &(&1.number == n)).rows,
            targets: season_targets(series, n),
            moves: %{}
          }
          |> search_sources(series.name)

        {:noreply, assign(socket, :modal, modal)}
    end
  end

  # Moving a season's episodes to other seasons: each move is staged in the
  # popup with the episode's dropdown ("" keeps it where it is), then saved
  # together.
  def handle_event(
        "stage_move",
        %{"path" => path, "season" => ""},
        %{assigns: %{modal: modal}} = socket
      ),
      do: {:noreply, assign(socket, :modal, %{modal | moves: Map.delete(modal.moves, path)})}

  def handle_event(
        "stage_move",
        %{"path" => path, "season" => n},
        %{assigns: %{modal: modal}} = socket
      ) do
    moves = Map.put(modal.moves, path, String.to_integer(n))
    {:noreply, assign(socket, :modal, %{modal | moves: moves})}
  end

  def handle_event("save_moves", _, %{assigns: %{modal: modal}} = socket) do
    modal.episodes
    |> Enum.filter(&Map.has_key?(modal.moves, &1.file["path"]))
    |> Enum.group_by(& &1.item.id)
    |> Enum.each(fn {_id, [row | _] = rows} ->
      moves = Map.new(rows, &{&1.file["path"], modal.moves[&1.file["path"]]})
      Import.move_to_seasons(Import.get!(row.item.id), moves, modal.tmdb_id)
    end)

    count = map_size(modal.moves)

    {:noreply,
     socket
     |> assign(:modal, nil)
     |> put_flash(:info, "Moved #{count} #{plural(count, "episode")}; matching them again.")
     |> load(:import)}
  end

  def handle_event(
        "find_season_search",
        %{"query" => query},
        %{assigns: %{modal: modal}} = socket
      ),
      do: {:noreply, assign(socket, :modal, search_sources(%{modal | picked: nil}, query))}

  def handle_event("pick_source", %{"tmdb_id" => source}, %{assigns: %{modal: modal}} = socket) do
    source = String.to_integer(source)

    if source == modal.tmdb_id,
      do: use_show_for_season(socket, modal),
      else: pick_entry(socket, modal, source)
  end

  def handle_event("pick_source_season", %{"season" => ""}, socket), do: {:noreply, socket}

  def handle_event("pick_source_season", %{"season" => n}, %{assigns: %{modal: modal}} = socket),
    do: apply_source(socket, modal, modal.picked.tmdb_id, String.to_integer(n))

  def handle_event("back_to_results", _, %{assigns: %{modal: modal}} = socket),
    do: {:noreply, assign(socket, :modal, %{modal | picked: nil})}

  def handle_event("close_modal", _, socket), do: {:noreply, assign(socket, :modal, nil)}

  def handle_event("preview_extra", params, %{assigns: %{modal: %{kind: :extra}}} = socket) do
    modal =
      Map.merge(socket.assigns.modal, %{
        extra: params["extra"],
        title: params["title"],
        season: params["season"]
      })

    {:noreply, assign(socket, :modal, modal)}
  end

  def handle_event("preview_extra", _params, socket), do: {:noreply, socket}

  def handle_event("mark_extra", %{"id" => id, "path" => path} = params, socket) do
    Import.choose(Import.get!(id), path, Map.take(params, ~w(tmdb_id extra title season)))
    {:noreply, socket |> assign(:modal, nil) |> load(:import)}
  end

  def handle_event("pair_subtitle", %{"id" => id, "path" => path, "target" => target}, socket) do
    choice =
      case target do
        "file:" <> file_id -> %{"file_id" => file_id}
        "video:" <> rel -> %{"video" => rel}
      end

    Import.choose_subtitle(Import.get!(id), path, choice)
    {:noreply, socket |> assign(:modal, nil) |> load(:import)}
  end

  def handle_event("pair_subtitle", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Pick a video.")}

  # ---- Libraries ------------------------------------------------------------

  def handle_event("validate_library", %{"library" => attrs}, socket) do
    form = Libraries.change(%Library{}, attrs) |> Map.put(:action, :validate) |> to_form()
    {:noreply, assign(socket, :new_library, form)}
  end

  def handle_event("create_library", %{"library" => attrs}, socket) do
    case Libraries.create(attrs) do
      {:ok, library} ->
        {:noreply, socket |> put_flash(:info, "Created #{library.name}.") |> load(:libraries)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :new_library, to_form(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Couldn't create the folders: #{inspect(reason)}")}
    end
  end

  def handle_event("rename", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :renaming, String.to_integer(id))}

  def handle_event("cancel_rename", _, socket), do: {:noreply, assign(socket, :renaming, nil)}

  def handle_event("save_name", %{"id" => id, "name" => name}, socket) do
    case Libraries.rename(Libraries.get!(id), name) do
      {:ok, _} ->
        {:noreply, socket |> assign(:renaming, nil) |> load(:libraries)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, "Name #{changeset_error(changeset)}.")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Couldn't rename the folders: #{inspect(reason)}")}
    end
  end

  def handle_event("move", %{"id" => id, "direction" => direction}, socket) do
    Libraries.move(Libraries.get!(id), String.to_existing_atom(direction))
    {:noreply, load(socket, :libraries)}
  end

  def handle_event("remove", %{"id" => id}, socket) do
    library = Libraries.get!(id)
    :ok = Libraries.remove(library)

    {:noreply,
     socket
     |> put_flash(:info, "Removed #{library.name}. Its folders are still in the Media directory.")
     |> load(:libraries)}
  end

  # ---- Trash -----------------------------------------------------------------

  def handle_event("restore", %{"name" => name}, socket) do
    case Trash.restore(name) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Moved back to the inbox; it's imported again.")
         |> load(:trash)}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("delete_entry", %{"name" => name}, socket) do
    Trash.delete(name)
    {:noreply, load(socket, :trash)}
  end

  def handle_event("empty_trash", _, socket) do
    Trash.empty()
    {:noreply, socket |> put_flash(:info, "The trash is empty.") |> load(:trash)}
  end

  # ---- Settings ---------------------------------------------------------------

  def handle_event("validate_settings", %{"settings" => attrs}, socket) do
    form = attrs |> Settings.change() |> Map.put(:action, :validate) |> to_form(as: :settings)
    {:noreply, assign(socket, :settings, form)}
  end

  def handle_event("save_settings", %{"settings" => attrs}, socket) do
    case Settings.update(attrs) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Settings saved.") |> load(:settings)}

      {:error, changeset} ->
        {:noreply, assign(socket, :settings, to_form(changeset, as: :settings))}
    end
  end

  # What a search typed on the page found: `%{query, results, movie}`. A TV
  # search that finds nothing is tried as a movie too, since a movie
  # dropped into a TV library's inbox is searched as a show; `movie` is
  # the one that matched.
  # ---- The Edit popup of a video: its season and episode, and how it joins
  # the other files of that episode (or movie)

  defp edit_modal(item, file) do
    show = item.library.kind == "shows" && Import.show(item.library, file["tmdb_id"])
    show = if match?(%Show{}, show), do: show
    season = Attention.season_of(file)
    episodes = season_episodes(show, season)
    choice = Map.get(item.manual, file["path"], %{})

    %{
      kind: :edit,
      item: item,
      file: file,
      show: show,
      show_kind: show && show.kind,
      seasons: if(show, do: Catalog.season_list(show), else: []),
      season: season,
      episodes: episodes,
      number: listed(current_number(file), episodes),
      as: choice["as"] || "part",
      of: choice["of"],
      part: choice["part"],
      edition: choice["edition"]
    }
    |> with_meets()
  end

  defp season_episodes(%Show{} = show, season) when is_integer(season),
    do: Store.season_episodes(show, season)

  defp season_episodes(_show, _season), do: []

  defp current_number(file),
    do: List.first(file["episodes"] || get_in(file, ["guess", "episodes"]) || [])

  defp listed(n, episodes), do: if(Enum.any?(episodes, &(&1.episode_number == n)), do: n)

  # The files the video meets as the chosen episode, and the choices that
  # depend on them: which one it joins, and its place among the parts.
  defp with_meets(modal) do
    meets =
      cond do
        modal.show && modal.number ->
          Import.meets(modal.item, modal.file, modal.season, modal.number)

        modal.show ->
          []

        true ->
          Import.meets(modal.item, modal.file)
      end

    library = Enum.filter(meets, &(&1["in"] == "library"))
    as = if modal.as == "replace" and library == [], do: "part", else: modal.as
    offered = if as == "replace", do: library, else: meets
    of = if Enum.any?(offered, &(&1["ref"] == modal.of)), do: modal.of, else: first_ref(offered)
    parts = Enum.find_value(meets, 1, &(&1["ref"] == of && &1["parts"]))

    part =
      if is_integer(modal.part) and modal.part in 1..(parts + 1), do: modal.part, else: parts + 1

    %{modal | of: of, part: part, as: as} |> Map.merge(%{meets: meets, parts: parts})
  end

  defp first_ref([%{"ref" => ref} | _]), do: ref
  defp first_ref([]), do: nil

  defp edit_changed(modal, params) do
    season = int(params["season"]) || modal.season

    {episodes, number} =
      if season == modal.season,
        do: {modal.episodes, int(params["episode"]) || modal.number},
        else: season_episodes(modal.show, season) |> then(&{&1, listed(modal.number, &1)})

    of = params["of"] || modal.of

    %{
      modal
      | season: season,
        episodes: episodes,
        number: listed(number, episodes) || if(modal.show, do: nil, else: number),
        as:
          if(params["as"] in ~w(part quality alternate replace), do: params["as"], else: modal.as),
        of: of,
        part: if(of == modal.of, do: int(params["part"]) || modal.part),
        edition: params["edition"] || modal.edition
    }
    |> with_meets()
  end

  defp int(nil), do: nil
  defp int(n) when is_integer(n), do: n

  defp int(text) do
    case Integer.parse(to_string(text)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp edit_ready?(%{show: %Show{}, number: nil}), do: false

  defp edit_ready?(%{meets: [_ | _], as: "alternate", edition: name}),
    do: (name || "") |> String.trim() != ""

  defp edit_ready?(_modal), do: true

  # What Save records for the video (`Cinema.Import.choose/3`).
  defp edit_choice(modal) do
    file = modal.file

    numbers =
      if modal.season == Attention.season_of(file) and modal.number == current_number(file) and
           file["episodes"] not in [nil, []],
         do: file["episodes"],
         else: [modal.number]

    episode = if modal.show, do: %{"season" => modal.season, "episodes" => numbers}, else: %{}

    join =
      case {modal.meets, modal.as} do
        {[], _} -> %{}
        {_, "part"} -> %{"as" => "part", "of" => modal.of, "part" => modal.part}
        {_, "alternate"} -> %{"as" => "alternate", "edition" => modal.edition}
        {_, "replace"} -> %{"as" => "replace", "of" => modal.of}
        {_, as} -> %{"as" => as}
      end

    %{"tmdb_id" => file["tmdb_id"]} |> Map.merge(episode) |> Map.merge(join)
  end

  defp typed_search(kind, query, year) do
    query = String.trim(query)

    with {:ok, results} <- Import.search(kind, query, year) do
      movie = if kind == "shows", do: closer_movie(query, year, List.first(results))
      {:ok, %{query: query, results: Enum.take(results, 8), movie: movie}}
    end
  end

  # The movie the words name, when it's a good match and a better one than
  # the best show.
  defp closer_movie(query, year, best_show) do
    case Import.search("movies", query, year) do
      {:ok, [%{score: score} = top | _]}
      when score >= 0.75 and (best_show == nil or score > best_show.score) ->
        top

      _ ->
        nil
    end
  end

  defp search_sources(modal, query) do
    {results, error} =
      case Import.search("shows", String.trim(query || ""), nil) do
        {:ok, results} ->
          {Enum.take(results, 8), nil}

        {:error, message} ->
          {nil, message}
      end

    %{modal | query: query, results: results, error: error}
  end

  # Another entry picked for a season: its only season is used, or the user
  # says which.
  defp pick_entry(socket, modal, source) do
    case Import.tmdb_seasons(source) do
      {:ok, [only]} ->
        apply_source(socket, modal, source, only.number)

      {:ok, seasons} ->
        name = Enum.find_value(modal.results, &(&1.tmdb_id == source && &1.title))
        picked = %{tmdb_id: source, name: name, seasons: seasons}
        {:noreply, assign(socket, :modal, %{modal | picked: picked})}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  # The series' own show picked for a season: every video of the season is
  # matched to it, keeping its season and episode numbers.
  defp use_show_for_season(socket, modal) do
    for {item, paths} <- Attention.season_files(modal.series, modal.season),
        do: Import.choose_show(Import.get!(item.id), paths, modal.tmdb_id)

    {:noreply,
     socket
     |> assign(:modal, nil)
     |> put_flash(
       :info,
       "#{season(modal.season)} is matched to #{modal.show_name}; importing it."
     )
     |> load(:import)}
  end

  defp apply_source(socket, modal, source, source_season) do
    series = modal.series
    files = Attention.season_files(series, modal.season)
    library = hd(series.items).library

    case Import.set_season_source(
           library,
           modal.tmdb_id,
           modal.season,
           source,
           source_season,
           files
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:modal, nil)
         |> put_flash(
           :info,
           "#{season(modal.season)} of #{modal.show_name} is read from that entry now."
         )
         |> load(:import)}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, error_text(message))}
    end
  end

  defp error_text(message) when is_binary(message), do: message
  defp error_text(message), do: inspect(message)

  # A held TV release that's waiting for matches is listed in its series;
  # any other release on its own.
  defp series_item?(item),
    do:
      item.library.kind == "shows" and item.status == "needs_match" and
        Enum.any?(item.files, &(&1["type"] in [nil, "video"]))

  # The series of the held TV releases, with what the page needs to know
  # about their shows (looked up here, grouped by `Attention`).
  defp series(items) do
    libraries = Map.new(items, &{&1.library_id, &1.library})

    by_title =
      for(
        item <- items,
        file <- item.files,
        title = get_in(file, ["guess", "title"]),
        do: {item.library_id, Cinema.Match.normalize(title), title}
      )
      |> Enum.uniq_by(fn {library_id, normalized, _} -> {library_id, normalized} end)
      |> Enum.flat_map(fn {library_id, normalized, title} ->
        case Import.show_id_by_title(library_id, title) do
          nil -> []
          id -> [{{library_id, normalized}, id}]
        end
      end)
      |> Map.new()

    pairs =
      for(
        item <- items,
        file <- item.files,
        is_integer(file["tmdb_id"]),
        do: {item.library_id, file["tmdb_id"]}
      ) ++ Enum.map(by_title, fn {{library_id, _}, id} -> {library_id, id} end)

    shows =
      pairs
      |> Enum.uniq_by(&elem(&1, 1))
      |> Map.new(fn {library_id, id} -> {id, show_info(libraries[library_id], id)} end)

    Attention.series(items, %{shows: shows, by_title: by_title})
  end

  defp show_info(library, id) do
    case Import.show(library, id) do
      nil ->
        %{name: Import.title_name(library, id), kind: nil, seasons: %{}}

      show ->
        seasons = Map.new(Catalog.season_list(show), &{&1.season_number, &1.name})
        %{name: show.name, kind: show.kind, seasons: seasons}
    end
  end

  # A release listed here that's being tried again (a match chosen, an
  # Unmatch, Try again) stays where it was, as it was shown, until the run
  # is over: then its rows change in place instead of leaving the list and
  # coming back. Returns the releases to list and the ids of those running.
  defp keep_rerunning(held, shown, active) do
    shown = Map.new(shown, &{&1.id, &1})

    running =
      for item <- active, previous = shown[item.id], do: %{item | status: previous.status}

    {Enum.sort_by(held ++ running, &{DateTime.to_unix(&1.inserted_at), &1.id}),
     MapSet.new(running, & &1.id)}
  end

  # A season that was listing its videos keeps listing them when it becomes
  # all matched (it would fold into one row under the user's hands).
  defp keep_open(expanded, before, now) do
    showing =
      for series <- before,
          season <- series.seasons,
          key = season_key(series, season),
          !season.matched or MapSet.member?(expanded, key),
          into: MapSet.new(),
          do: key

    now
    |> Enum.flat_map(fn series ->
      for season <- series.seasons, season.matched, do: season_key(series, season)
    end)
    |> Enum.filter(&MapSet.member?(showing, &1))
    |> MapSet.new()
    |> MapSet.union(expanded)
  end

  defp season_key(series, season), do: "#{series.id}:#{season.number}"

  defp find_series(socket, id), do: Enum.find(socket.assigns.series, &(&1.id == id))

  # The seasons a season's episodes can move to: the show's (as catalogued)
  # and the series' (as its files say), but not the season itself.
  defp season_targets(series, n) do
    catalogued =
      case series.tmdb_id && Import.show(hd(series.items).library, series.tmdb_id) do
        %Show{} = show -> Enum.map(Catalog.season_list(show), &{&1.season_number, &1.name})
        _ -> []
      end

    (catalogued ++ Enum.map(series.seasons, &{&1.number, &1.name}))
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.reject(&(elem(&1, 0) == n))
    |> Enum.sort_by(&{elem(&1, 0) == 0, elem(&1, 0)})
  end

  defp changeset_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Enum.map_join(", ", fn {_, msgs} -> Enum.join(msgs, ", ") end)
  end

  defp status do
    %{
      config_path: Config.display_path(),
      config_version: Config.current_version(),
      media_dir: Config.display_path(Paths.media_dir()),
      main_db: Config.display_path(Paths.main_db()),
      metadata_db: Config.display_path(Paths.metadata_db()),
      images: Config.display_path(Paths.images_dir()),
      cache: Config.display_path(Paths.cache_dir()),
      secrets: Cinema.Env.presence() |> Enum.sort(),
      tools:
        for key <- [:ffmpeg_path, :ffprobe_path] do
          name = Settings.get(key)
          {name, System.find_executable(name)}
        end,
      version: Application.spec(:cinema, :vsn) |> to_string(),
      transcoding: transcoding(Cinema.Stream.Encoder.current())
    }
  end

  # A SQLite database is its file plus the write-ahead log beside it.
  defp storage_usage do
    db = fn path -> Enum.sum_by(["", "-wal", "-shm"], &Cinema.FS.usage(path <> &1)) end

    %{
      media_dir: Cinema.FS.usage(Paths.media_dir()),
      main_db: db.(Paths.main_db()),
      metadata_db: db.(Paths.metadata_db()),
      images: Cinema.FS.usage(Paths.images_dir()),
      cache: Cinema.FS.usage(Paths.cache_dir())
    }
  end

  defp transcoding(encoder) do
    using =
      case encoder do
        :vaapi ->
          device = Settings.get(:hwaccel_device)
          name = Cinema.GPU.name(device)

          [
            {"Transcoding with", if(name, do: "VAAPI · #{name}", else: "VAAPI")},
            {"Device", device}
          ]

        :qsv ->
          [{"Transcoding with", "Quick Sync"}]

        :software ->
          [{"Transcoding with", "CPU (libx264)"}]
      end

    using ++ Cinema.Stream.Encoder.work(encoder)
  end

  # ---- Rendering ----------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav}>
      <header class="section">
        <h1 class="title page-title">Config</h1>
        <nav class="tabs" aria-label="Config sections">
          <.link
            :for={{key, label} <- @tabs}
            patch={~p"/config/#{key}"}
            aria-current={@tab == key && "page"}
          >
            {label}
            <span
              :if={key == :import and @tab == :import and @held != []}
              class="count"
            >{length(@held)}</span>
          </.link>
        </nav>
      </header>

      <.import_tab
        :if={@tab == :import}
        held={@held}
        series={@series}
        releases={@releases}
        active={@active}
        recent={@recent}
        searches={@searches}
        movie_libraries={@movie_libraries}
        expanded={@expanded}
        rerunning={@rerunning}
      />
      <.libraries_tab
        :if={@tab == :libraries}
        libraries={@libraries}
        usage={@library_usage}
        form={@new_library}
        renaming={@renaming}
      />
      <.trash_tab :if={@tab == :trash} entries={@trash} days={@trash_days} />
      <.settings_tab :if={@tab == :settings} form={@settings} />
      <.status_tab :if={@tab == :status} status={@status} usage={@storage_usage} />
      <.import_modal :if={@modal} modal={@modal} />
    </Layouts.app>
    """
  end

  # ---- Import tab

  defp import_tab(assigns) do
    ~H"""
    <section class="section">
      <div class="section__head">
        <h2>Needs attention</h2>
        <button type="button" class="button" phx-click="scan">Scan now</button>
      </div>
      <p :if={@held == []} class="muted">
        Nothing. Files dropped into an inbox (<span class="num">Inbox/&lt;Library&gt;</span>) are imported once they stop changing.
      </p>
      <.series_block
        :for={series <- @series}
        series={series}
        search={@searches[series.id]}
        movie_libraries={@movie_libraries}
        expanded={@expanded}
        rerunning={@rerunning}
      />
      <.release
        :for={item <- @releases}
        item={item}
        search={@searches[item.id]}
        movie_libraries={@movie_libraries}
        busy={MapSet.member?(@rerunning, item.id)}
      />
    </section>

    <section :if={@active != []} class="section">
      <h2 class="section__head">In progress</h2>
      <ul class="rows">
        <li :for={item <- @active} class="row--table">
          <span class="video__path">{item.inbox_path}</span>
          <span class="small muted">{item.library.name}</span>
          <span class="small">{status_label(item.status)}</span>
        </li>
      </ul>
    </section>

    <section class="section">
      <h2 class="section__head">Recent</h2>
      <p :if={@recent == []} class="muted">No imports yet.</p>
      <ul class="rows">
        <li :for={{item, titles} <- @recent} class="row--table">
          <span :if={titles == []} class="video__path">{item.inbox_path}</span>
          <span :if={titles != []}>
            <.title_link :for={{title, i} <- Enum.with_index(titles)} title={title} first={i == 0} />
          </span>
          <span class="small muted">{item.library.name}</span>
          <span class="small">{summary(item)}</span>
          <time class="small muted num">{Calendar.strftime(item.updated_at, "%Y-%m-%d %H:%M")}</time>
        </li>
      </ul>
    </section>
    """
  end

  attr :title, :any, required: true
  attr :first, :boolean, default: true

  # A title an import went into, linking to its page (the player).
  defp title_link(assigns) do
    ~H"""
    <span :if={!@first}>, </span><.link navigate={title_path(@title)}>{title_name(@title)}</.link>
    """
  end

  defp title_path(%Movie{id: id}), do: ~p"/movies/#{id}"
  defp title_path(%Show{id: id}), do: ~p"/shows/#{id}"

  defp title_name(%Movie{title: name, year: year}), do: with_year(name, year)
  defp title_name(%Show{name: name, year: year}), do: with_year(name, year)

  defp with_year(name, nil), do: name
  defp with_year(name, year), do: "#{name} (#{year})"

  attr :series, :map, required: true
  attr :search, :map, default: nil
  attr :movie_libraries, :list, default: []
  attr :expanded, :any, default: MapSet.new()
  attr :rerunning, :any, default: MapSet.new(), doc: "ids of its releases being tried again"

  # A series held for the user: its name and type, then its loose episodes
  # and its seasons, each season with its own Edit. A season whose videos are
  # all matched is one row, its videos counted rather than listed, until
  # it's opened.
  defp series_block(assigns) do
    ~H"""
    <section class="attention-section" id={"series-#{@series.id}"}>
      <div class="attention-show__head">
        <h3 class="release__name">{@series.name}</h3>
        <div class="form-row">
          <.kind_form
            :if={@series.tmdb_id}
            id={"show-kind-#{@series.library_id}-#{@series.tmdb_id}"}
            item={hd(@series.items)}
            tmdb_id={@series.tmdb_id}
            kind={@series.kind}
          />
          <button
            type="button"
            class="button"
            phx-click="retry_series"
            phx-value-series={@series.id}
          >
            Try again
          </button>
        </div>
      </div>

      <div :if={series_search?(@series)} class="video">
        <div>
          <p class="label">Search TMDB shows</p>
          <p class="small muted">
            {if @series.tmdb_id,
              do: "The show you pick is used for the videos that aren't matched.",
              else: "The show you pick is used for every video of this series."}
          </p>
        </div>
        <div class="stack">
          <form
            id={"series-search-#{@series.id}"}
            class="form-row"
            phx-submit="search_series"
            phx-value-series={@series.id}
          >
            <label class="field" style="flex: 1">
              <span class="small muted">Title</span>
              <input class="input" name="query" value={@series.title} />
            </label>
            <label class="field">
              <span class="small muted">Year</span>
              <input class="input input--short" name="year" inputmode="numeric" />
            </label>
            <button class="button">Search</button>
          </form>
          <div :if={@search && @search.results != []} class="candidates">
            <div :for={c <- @search.results} class="candidate">
              <.poster path={c.poster_path} />
              <span>{c.title} <span class="muted num">{c.year}</span></span>
              <button
                type="button"
                class="button"
                phx-click="choose_series_show"
                phx-value-series={@series.id}
                phx-value-tmdb_id={c.tmdb_id}
              >
                Use this
              </button>
            </div>
          </div>
          <.search_note
            :if={@search}
            search={@search}
            movie_libraries={@movie_libraries}
            target={%{"series" => @series.id}}
          />
        </div>
      </div>

      <.file_row
        :for={row <- @series.loose}
        item={row.item}
        file={row.file}
        busy={MapSet.member?(@rerunning, row.item.id)}
      />

      <div :for={season <- @series.seasons} class="attention-season">
        <div class="attention-season__head">
          <div class="attention-season__name">
            <h4 class="attention-season__title">
              {season_title(@series.kind, season.number, season.name)}
            </h4>
            <span :if={season.matched} class="tag tag--muted">{season_count(season.rows)}</span>
          </div>
          <div class="attention-season__end">
            <button
              :if={season.matched}
              type="button"
              class="link-button"
              phx-click="toggle_season"
              phx-value-key={"#{@series.id}:#{season.number}"}
              aria-expanded={to_string(MapSet.member?(@expanded, "#{@series.id}:#{season.number}"))}
            >
              {if MapSet.member?(@expanded, "#{@series.id}:#{season.number}"),
                do: "Hide episodes",
                else: "Show episodes"}
            </button>
            <span :if={season.matched} class="tag tag--muted">Matched</span>
            <button
              :if={matched_rows(season) != []}
              type="button"
              class="button"
              phx-click="unmatch_season"
              phx-value-series={@series.id}
              phx-value-season={season.number}
              data-confirm={unmatch_season_confirm(@series.kind, season)}
            >
              Unmatch
            </button>
            <button
              :if={@series.tmdb_id && season.number != 0}
              type="button"
              class="button"
              phx-click="open_season_edit"
              phx-value-series={@series.id}
              phx-value-season={season.number}
            >
              Edit
            </button>
          </div>
        </div>
        <.file_row
          :for={row <- season.rows}
          :if={!season.matched or MapSet.member?(@expanded, "#{@series.id}:#{season.number}")}
          item={row.item}
          file={row.file}
          busy={MapSet.member?(@rerunning, row.item.id)}
        />
      </div>

      <div :if={@series.subtitles != []} class="attention-season">
        <div class="attention-season__head">
          <h4 class="attention-season__title">Subtitles</h4>
        </div>
        <.file_row
          :for={row <- @series.subtitles}
          item={row.item}
          file={row.file}
          busy={MapSet.member?(@rerunning, row.item.id)}
        />
      </div>
    </section>
    """
  end

  attr :item, :map, required: true
  attr :search, :map, default: nil
  attr :movie_libraries, :list, default: []
  attr :busy, :boolean, default: false, doc: "being tried again: its actions wait"

  defp release(assigns) do
    ~H"""
    <article class="release" id={"release-#{@item.id}"} aria-busy={@busy && "true"}>
      <div class="release__head">
        <h3 class="release__name">{@item.inbox_path}</h3>
        <span class="small">
          <span class="tag">{status_label(@item.status)}</span>
          <span class="muted">{@item.library.name}</span>
        </span>
      </div>
      <p :if={@item.message} class="stack">{@item.message}</p>

      <div
        :if={@item.status in ["failed", "needs_match"]}
        class="form-row"
        inert={@busy}
        style="margin-top: var(--space-2)"
      >
        <button type="button" class="button" phx-click="retry" phx-value-id={@item.id}>Try again</button>
      </div>

      <div
        :if={@item.status == "duplicate"}
        class="form-row"
        style="margin-top: var(--space-2)"
        inert={@busy}
      >
        <button
          type="button"
          class="button"
          phx-click="decide"
          phx-value-id={@item.id}
          phx-value-decision="replace"
        >
          Replace the old files
        </button>
        <button
          type="button"
          class="button"
          phx-click="decide"
          phx-value-id={@item.id}
          phx-value-decision="keep_both"
        >
          Keep both
        </button>
        <button
          type="button"
          class="button"
          phx-click="decide"
          phx-value-id={@item.id}
          phx-value-decision="discard"
          data-confirm="Move this release to the trash?"
        >
          Discard the new one
        </button>
      </div>

      <.file_row :for={file <- @item.files} item={@item} file={file} busy={@busy} />

      <div :if={@item.status == "needs_match" and unmatched(@item) != []} class="video">
        <div>
          <p class="label">
            {if @item.library.kind == "shows", do: "Search TMDB shows", else: "Search TMDB movies"}
          </p>
          <p class="small muted">
            {if @item.library.kind == "shows",
              do: "The show you pick is used for every video above that isn't matched.",
              else: "Pick the movie for the videos above."}
          </p>
        </div>
        <div class="stack" inert={@busy}>
          <form class="form-row" phx-submit="search" phx-value-id={@item.id}>
            <label class="field" style="flex: 1">
              <span class="small muted">Title</span>
              <input class="input" name="query" value={first_title(@item)} />
            </label>
            <label class="field">
              <span class="small muted">Year</span>
              <input class="input input--short" name="year" inputmode="numeric" />
            </label>
            <button class="button">Search</button>
          </form>
          <.results :if={@search && @search.results != []} item={@item} results={@search.results} />
          <.search_note
            :if={@search}
            search={@search}
            movie_libraries={@movie_libraries}
            target={%{"id" => @item.id}}
          />
        </div>
      </div>
    </article>
    """
  end

  attr :id, :string, required: true
  attr :item, :map, required: true
  attr :tmdb_id, :integer, required: true
  attr :kind, :string, default: nil

  # A show's type, chosen once per show.
  defp kind_form(assigns) do
    ~H"""
    <form id={@id} phx-change="set_show_kind">
      <input type="hidden" name="item_id" value={@item.id} />
      <input type="hidden" name="tmdb_id" value={@tmdb_id} />
      <label class="field field--inline">
        <span class="small muted">Type</span>
        <select class="select" name="kind">
          <option
            :for={{value, label} <- ShowKind.all()}
            value={value}
            selected={value == (@kind || ShowKind.default())}
          >
            {label}
          </option>
        </select>
      </label>
    </form>
    """
  end

  attr :item, :map, required: true
  attr :file, :map, required: true
  attr :busy, :boolean, default: false, doc: "its release is being tried again: no actions"

  defp file_row(assigns) do
    ~H"""
    <div class="video" aria-busy={@busy && "true"}>
      <div :if={@file["status"] in ["matched", "conflict"] and video_row?(@file)}>
        <p>{@file["episode_label"] || @file["match"] || @file["path"]}</p>
        <p :if={@file["episode_label"] || @file["match"]} class="small muted video__path">
          {@file["path"]}
        </p>
        <p :if={@file["embedded_title"]} class="small muted">
          Title in the file: {@file["embedded_title"]}
        </p>
      </div>
      <div :if={@file["status"] not in ["matched", "conflict"] or not video_row?(@file)}>
        <p class="video__path">{@file["path"]}</p>
        <p :if={@file["type"] == "subtitle"} class="small muted">
          Subtitle{if @file["language"], do: " · #{String.upcase(@file["language"])}"}
        </p>
        <p :if={@file["type"] != "subtitle"} class="small muted">{guess_label(@file["guess"])}</p>
        <p :if={@file["embedded_title"]} class="small muted">
          Title in the file: {@file["embedded_title"]}
        </p>
        <p :if={@file["label"]} class="small muted">{@file["label"]}</p>
      </div>
      <div class="stack" inert={@busy}>
        <p :if={@file["status"] == "matched"} class="video__end">
          <span class="tag tag--muted">
            {cond do
              @file["extra"] -> "Extra"
              @file["placement"] -> @file["placement"]
              true -> "Matched"
            end}
          </span>
        </p>
        <p :if={@file["status"] == "matched" and @file["type"] == "subtitle"}>{@file["match"]}</p>
        <p :if={@file["status"] == "duplicate"}>{@file["match"]}</p>
        <p :if={@file["reason"]}>
          <span :if={@file["not_listed"]} class="tag">Not on TMDB</span>
          {@file["reason"]}
        </p>
        <p :if={suggestion = top_suggestion(@file)} class="small muted">
          Suggested: {suggestion}
        </p>
        <div :if={@file["existing"] not in [nil, []]} class="small">
          <p class="label">Already in the library</p>
          <p :for={e <- @file["existing"]} class="video__path">
            {e["path"]} <span class="muted">{e["label"]}</span>
          </p>
        </div>
        <div :if={@file["conflicts"] not in [nil, []]} class="small">
          <p :for={c <- @file["conflicts"]} class="video__path">
            {c["path"]} <span class="muted">{meets_label(c)}</span>
          </p>
        </div>
        <.candidates
          :if={@file["status"] == "unmatched" and @file["candidates"] not in [nil, []]}
          item={@item}
          path={@file["path"]}
          candidates={@file["candidates"]}
        />
        <div
          :if={edit?(@item, @file) or unmatch?(@item, @file) or choose_video?(@file)}
          class="form-row"
        >
          <button
            :if={edit?(@item, @file)}
            type="button"
            class="button"
            phx-click="open_edit"
            phx-value-id={@item.id}
            phx-value-path={@file["path"]}
          >
            Edit
          </button>
          <button
            :if={unmatch?(@item, @file)}
            type="button"
            class="button"
            phx-click="unmatch"
            phx-value-id={@item.id}
            phx-value-path={@file["path"]}
          >
            Unmatch
          </button>
          <button
            :if={choose_video?(@file)}
            type="button"
            class="button"
            phx-click="open_subtitle"
            phx-value-id={@item.id}
            phx-value-path={@file["path"]}
          >
            Choose video
          </button>
        </div>
      </div>
    </div>
    """
  end

  defp candidates(assigns) do
    ~H"""
    <div class="candidates">
      <div :for={c <- @candidates} class="candidate">
        <.poster path={c["poster_path"]} />
        <span>{c["title"]} <span class="muted num">{c["year"]}</span></span>
        <button
          type="button"
          class="button"
          phx-click="choose"
          phx-value-id={@item.id}
          phx-value-path={@path}
          phx-value-tmdb_id={c["tmdb_id"]}
        >
          Use this
        </button>
      </div>
    </div>
    """
  end

  attr :search, :map, required: true
  attr :movie_libraries, :list, required: true
  attr :target, :map, required: true, doc: "phx-value-* of the move: the series or the release"

  # Under a search's results: that it found nothing, or that its words name
  # a movie better than any show, in which case the release is probably in
  # the wrong inbox and can be moved from here.
  defp search_note(assigns) do
    movie = assigns.search.movie
    assigns = assign(assigns, :movie, movie && with_year(movie.title, movie.year))

    ~H"""
    <p :if={@search.results == [] and !@movie} class="muted">Nothing found.</p>
    <div :if={@movie} class="stack">
      <p :if={@search.results == []}>
        No show on TMDB is called “{@search.query}”. There's a movie, {@movie}: this release may be
        in the wrong inbox.
      </p>
      <p :if={@search.results != []}>
        A movie, {@movie}, matches “{@search.query}” better than these shows: this release may be in
        the wrong inbox.
      </p>
      <div :if={@movie_libraries != []} class="form-row">
        <button
          :for={library <- @movie_libraries}
          type="button"
          class="button"
          phx-click="move_library"
          phx-value-library={library.id}
          {Map.new(@target, fn {k, v} -> {"phx-value-#{k}", v} end)}
        >
          Move to {library.name}
        </button>
      </div>
    </div>
    """
  end

  defp results(assigns) do
    ~H"""
    <div class="candidates">
      <div :for={c <- @results} class="candidate">
        <.poster path={c.poster_path} />
        <span>{c.title} <span class="muted num">{c.year}</span></span>
        <button
          :if={@item.library.kind == "shows"}
          type="button"
          class="button"
          phx-click="choose_show"
          phx-value-id={@item.id}
          phx-value-tmdb_id={c.tmdb_id}
        >
          Use this
        </button>
        <span :if={@item.library.kind != "shows"} class="row__actions">
          <button
            :for={file <- unmatched(@item)}
            type="button"
            class="button"
            phx-click="choose"
            phx-value-id={@item.id}
            phx-value-path={file["path"]}
            phx-value-tmdb_id={c.tmdb_id}
          >
            {if length(unmatched(@item)) > 1,
              do: "Use for #{Path.basename(file["path"])}",
              else: "Use this"}
          </button>
        </span>
      </div>
    </div>
    """
  end

  defp video_row?(file), do: file["type"] in [nil, "video"]

  # A matched video of a held release can be sent back to be matched by hand.
  defp unmatch?(item, file),
    do: video_row?(file) and file["status"] == "matched" and item.status in Item.held()

  # A series whose show is known is searched again only for its videos
  # without one (unmatched by hand); the show picked is used for just those.
  defp series_search?(series), do: !series.tmdb_id or showless(series) != []

  defp showless(series) do
    for row <- series.loose ++ Enum.flat_map(series.seasons, & &1.rows),
        row.file["status"] == "unmatched" and is_nil(row.file["tmdb_id"]),
        do: row
  end

  defp series_show_files(%{tmdb_id: nil} = series), do: Attention.series_files(series)

  defp series_show_files(series), do: series |> showless() |> by_item()

  # The videos of a season that can be unmatched: its matched ones.
  defp matched_rows(season),
    do: Enum.filter(season.rows, &(video_row?(&1.file) and &1.file["status"] == "matched"))

  defp unmatch_season_confirm(kind, season) do
    title = season_title(kind, season.number, season.name)

    if season.matched,
      do: "Unmatch every video of #{title}?",
      else: "Unmatch the matched videos of #{title}? The others stay as they are."
  end

  # Rows as `[{item, [path]}]`, by release.
  defp by_item(rows) do
    rows
    |> Enum.group_by(& &1.item.id)
    |> Enum.map(fn {_id, rows} -> {hd(rows).item, Enum.map(rows, & &1.file["path"])} end)
  end

  # A video of a held release whose title is known, matched or not: its
  # season and episode can be changed (TV), it can join the other files of
  # its episode (or movie) as a part or another version, or it can be
  # marked as an extra.
  defp edit?(item, file),
    do:
      video_row?(file) and item.status in ["needs_match", "duplicate"] and
        file["status"] in ["matched", "unmatched", "duplicate", "conflict"] and
        file["tmdb_id"] != nil

  # "In the library · 1080p h264 · 2 parts"
  defp meets_label(m),
    do:
      [
        if(m["in"] == "library", do: "In the library", else: "In this release"),
        m["label"],
        m["parts"] > 1 && "#{m["parts"]} parts"
      ]
      |> Enum.reject(&(&1 in [nil, false, ""]))
      |> Enum.join(" · ")

  defp choose_video?(file),
    do:
      file["type"] == "subtitle" and file["status"] == "unpaired" and
        (file["suggestions"] || file["library"] || []) != []

  defp top_suggestion(%{"type" => "subtitle", "status" => "unpaired"} = file) do
    case file["suggestions"] || file["library"] || [] do
      [%{"reason" => reason} = s | _] when is_binary(reason) -> "#{s["label"]} (#{reason})"
      _ -> nil
    end
  end

  defp top_suggestion(_file), do: nil

  # ---- Modals

  attr :modal, :map, required: true

  defp import_modal(%{modal: %{kind: :extra}} = assigns) do
    ~H"""
    <.modal id="extra-modal" title="Mark as extra" on_close="close_modal">
      <:subtitle>{@modal.file["path"]}</:subtitle>
      <form
        id="extra-form"
        class="modal__body"
        phx-submit="mark_extra"
        phx-change="preview_extra"
        phx-value-id={@modal.item.id}
      >
        <input type="hidden" name="path" value={@modal.file["path"]} />
        <input type="hidden" name="tmdb_id" value={@modal.file["tmdb_id"]} />
        <div class="form-grid">
          <div class="field">
            <span class="small muted">Belongs to</span>
            <span class="lead">{@modal.title_name || "TMDB #{@modal.file["tmdb_id"]}"}</span>
          </div>
          <label class="field">
            <span class="small muted">Kind</span>
            <select class="select" name="extra">
              <option
                :for={kind <- extra_kinds()}
                value={kind}
                selected={kind == @modal.extra}
              >
                {Cinema.Naming.extra_dir(kind)}
              </option>
            </select>
          </label>
          <label class="field">
            <span class="small muted">Title</span>
            <input class="input" name="title" value={@modal.title} required />
          </label>
          <label :if={@modal.item.library.kind == "shows"} class="field">
            <span class="small muted">Season</span>
            <input
              class="input input--short"
              name="season"
              inputmode="numeric"
              value={@modal.season}
            />
            <span class="field__hint">Empty for the whole show; 0 is Specials.</span>
          </label>
        </div>
        <p class="field__hint" style="margin-top: var(--space-3)">
          Saved as <span class="num">{extra_preview(@modal)}</span>
        </p>
        <div class="modal__actions">
          <button class="button button--primary">Mark as extra</button>
          <button type="button" class="link-button" phx-click="close_modal">Cancel</button>
        </div>
      </form>
    </.modal>
    """
  end

  defp import_modal(%{modal: %{kind: :subtitle}} = assigns) do
    ~H"""
    <.modal id="subtitle-modal" title="Which video is this subtitle for?" on_close="close_modal">
      <:subtitle>
        {@modal.file["path"]}
        {if @modal.file["language"], do: " · #{String.upcase(@modal.file["language"])}"}
      </:subtitle>
      <form
        id="subtitle-form"
        class="modal__body"
        phx-submit="pair_subtitle"
        phx-value-id={@modal.item.id}
      >
        <input type="hidden" name="path" value={@modal.file["path"]} />
        <label
          :for={{s, i} <- Enum.with_index(@modal.file["suggestions"] || [])}
          class="choice"
        >
          <input type="radio" name="target" value={"video:" <> s["path"]} checked={i == 0} />
          <span class="choice__name">
            {s["label"]} <span class="small muted">{Path.basename(s["path"])}</span>
          </span>
          <span class="small muted">{s["reason"]}</span>
        </label>
        <label :for={{s, i} <- Enum.with_index(@modal.file["library"] || [])} class="choice">
          <input type="radio" name="target" value={"file:#{s["file_id"]}"} checked={i == 0} />
          <span class="choice__name">
            {s["label"]} <span class="small muted">{s["path"]}</span>
          </span>
          <span class="small muted">{s["reason"]}</span>
        </label>
        <p class="field__hint" style="margin-top: var(--space-2)">
          It's named after the video, and numbered if that video already has a subtitle in this language.
        </p>
        <div class="modal__actions">
          <button class="button button--primary">Use this video</button>
          <button type="button" class="link-button" phx-click="close_modal">Cancel</button>
        </div>
      </form>
    </.modal>
    """
  end

  defp import_modal(%{modal: %{kind: :edit}} = assigns) do
    ~H"""
    <.modal id="edit-modal" title="Edit" on_close="close_modal">
      <:subtitle>{@modal.file["path"]}</:subtitle>
      <form id="edit-form" class="modal__body" phx-change="edit_change" phx-submit="save_edit">
        <.modal_row :if={@modal.show} label="Season">
          <p :if={@modal.seasons == []} class="muted">No seasons of this show are catalogued.</p>
          <select
            :if={@modal.seasons != []}
            class="select select--inline"
            name="season"
            aria-label="Season"
          >
            <option
              :for={s <- @modal.seasons}
              value={s.season_number}
              selected={s.season_number == @modal.season}
            >
              {[
                season_title(@modal.show_kind, s.season_number, s.name),
                s.episode_count && "#{s.episode_count} #{plural(s.episode_count, "episode")}"
              ]
              |> Enum.reject(&(&1 in [nil, false]))
              |> Enum.join(" · ")}
            </option>
          </select>
        </.modal_row>
        <.modal_row :if={@modal.show} label="Episode">
          <p :if={@modal.episodes == []} class="muted">TMDB lists no episodes in this season.</p>
          <select
            :if={@modal.episodes != []}
            class="select select--inline"
            name="episode"
            aria-label="Episode"
          >
            <option :if={!@modal.number} value="" selected>Choose an episode…</option>
            <option
              :for={e <- @modal.episodes}
              value={e.episode_number}
              selected={e.episode_number == @modal.number}
            >
              {episode_option(e)}
            </option>
          </select>
          <p :if={@modal.file["not_listed"] && !@modal.number} class="field__hint">
            TMDB doesn't list the episode the file's name gives. Pick the one it is.
          </p>
          <.joins :if={@modal.meets != []} modal={@modal} what="episode" />
        </.modal_row>
        <.modal_row :if={!@modal.show and @modal.meets != []} label="Movie">
          <.joins modal={@modal} what="movie" />
        </.modal_row>
        <.modal_row label="Extra">
          <button
            type="button"
            class="button"
            phx-click="open_extra"
            phx-value-id={@modal.item.id}
            phx-value-path={@modal.file["path"]}
          >
            Mark as extra…
          </button>
        </.modal_row>
        <div class="modal__actions">
          <button class="button button--primary" disabled={!edit_ready?(@modal)}>Save</button>
          <button type="button" class="link-button" phx-click="close_modal">Cancel</button>
        </div>
      </form>
    </.modal>
    """
  end

  defp import_modal(%{modal: %{kind: :season_edit}} = assigns) do
    ~H"""
    <.modal id="season-edit-modal" title={"Edit #{season(@modal.season)}"} on_close="close_modal">
      <:subtitle>{@modal.show_name}</:subtitle>
      <div class="modal__body">
        <.modal_row label="Find on TMDB">
          <p class="field__hint">
            Pick the show to match every file of the season to it. When TMDB lists this season as
            an entry of its own, pick that entry: its episodes become this season's, keeping their
            numbers.
          </p>
          <form id="find-season-form" class="form-row" phx-submit="find_season_search">
            <label class="field" style="flex: 1">
              <span class="small muted">Title</span>
              <input class="input" name="query" value={@modal.query} />
            </label>
            <button class="button">Search</button>
          </form>

          <div :if={@modal.picked == nil} class="picks">
            <p :if={@modal.error} class="field__error">{@modal.error}</p>
            <p :if={@modal.results == []} class="muted">Nothing found.</p>
            <button
              :for={c <- @modal.results || []}
              type="button"
              class="pick pick--poster"
              phx-click="pick_source"
              phx-value-tmdb_id={c.tmdb_id}
            >
              <.poster path={c.poster_path} />
              <span class="pick__name">
                {c.title}
                <span :if={c.tmdb_id == @modal.tmdb_id} class="small muted">This show</span>
              </span>
              <span class="small muted num">{c.year}</span>
            </button>
          </div>

          <div :if={@modal.picked}>
            <p class="label">Which season of {@modal.picked.name}?</p>
            <form id="source-season-form" phx-change="pick_source_season">
              <select class="select select--inline" name="season" aria-label="Season">
                <option value="" selected>Choose a season…</option>
                <option :for={s <- @modal.picked.seasons} value={s.number}>
                  {[
                    s.name || season(s.number),
                    s.year,
                    s.episode_count && "#{s.episode_count} #{plural(s.episode_count, "episode")}"
                  ]
                  |> Enum.reject(&(&1 in [nil, false]))
                  |> Enum.join(" · ")}
                </option>
              </select>
            </form>
          </div>
        </.modal_row>

        <.modal_row :if={@modal.episodes != []} label="Episodes">
          <div class="picks">
            <div :for={{row, i} <- Enum.with_index(@modal.episodes)} class="episode-move">
              <div class="episode-move__line">
                <span>
                  {row.file["episode_label"] || Path.basename(row.file["path"])}
                  <span class="small muted video__path">{row.file["path"]}</span>
                </span>
                <form
                  :if={@modal.targets != []}
                  id={"move-episode-#{i}"}
                  phx-change="stage_move"
                >
                  <input type="hidden" name="path" value={row.file["path"]} />
                  <select class="select select--inline" name="season" aria-label="Move to">
                    <option value="" selected={!@modal.moves[row.file["path"]]}>
                      Stays in {season_title(
                        @modal.series.kind,
                        @modal.season,
                        target_name(@modal.targets, @modal.season)
                      )}
                    </option>
                    <option
                      :for={{n, name} <- @modal.targets}
                      value={n}
                      selected={@modal.moves[row.file["path"]] == n}
                    >
                      To {season_title(@modal.series.kind, n, name)}
                    </option>
                  </select>
                </form>
              </div>
            </div>
          </div>
          <p :if={@modal.targets == []} class="muted">This show has no other season.</p>
          <p class="field__hint">An episode keeps its number in the season it moves to.</p>
        </.modal_row>
      </div>
      <div class="modal__actions">
        <button
          :if={@modal.moves != %{}}
          type="button"
          class="button button--primary"
          phx-click="save_moves"
        >
          Save
        </button>
        <button :if={@modal.picked} type="button" class="link-button" phx-click="back_to_results">
          Back to results
        </button>
        <button type="button" class="link-button" phx-click="close_modal">Cancel</button>
      </div>
    </.modal>
    """
  end

  attr :modal, :map, required: true
  attr :what, :string, required: true, doc: "episode or movie"

  # Under the episode: the other files it already has, and how this one
  # joins them.
  defp joins(assigns) do
    ~H"""
    <div class="joins">
      <p>{meets_note(@modal.meets, @what)}</p>
      <p :for={m <- @modal.meets} class="small video__path">
        {m["path"]} <span class="muted">{meets_label(m)}</span>
      </p>
      <p class="label joins__head">Add this file as</p>
      <div class="joins__choices">
        <label class="choice">
          <input type="radio" name="as" value="part" checked={@modal.as == "part"} />
          <span class="choice__name">A part of the same {@what}</span>
          <span></span>
        </label>
        <div :if={@modal.as == "part"} class="choice__more">
          <label :if={length(@modal.meets) > 1} class="field">
            <span class="small muted">Part of</span>
            <select class="select" name="of">
              <option :for={m <- @modal.meets} value={m["ref"]} selected={m["ref"] == @modal.of}>
                {Path.basename(m["path"])}
              </option>
            </select>
          </label>
          <label class="field">
            <span class="small muted">Part</span>
            <select class="select" name="part">
              <option :for={n <- 1..(@modal.parts + 1)} value={n} selected={n == @modal.part}>
                {n}
              </option>
            </select>
          </label>
          <p class="field__hint">
            It will be included as part {@modal.part} of {@modal.parts + 1} of the same {@what}, played
            one after another.
          </p>
        </div>
        <label class="choice">
          <input type="radio" name="as" value="quality" checked={@modal.as == "quality"} />
          <span class="choice__name">Another quality</span>
          <span class="small muted">{@modal.file["label"]}</span>
        </label>
        <label class="choice">
          <input type="radio" name="as" value="alternate" checked={@modal.as == "alternate"} />
          <span class="choice__name">An alternate version</span>
          <span class="small muted">Another cut</span>
        </label>
        <div :if={@modal.as == "alternate"} class="choice__more">
          <label class="field">
            <span class="small muted">Name</span>
            <input
              class="input"
              name="edition"
              value={@modal.edition}
              placeholder="Extended"
              phx-debounce="300"
              required
            />
          </label>
          <p class="field__hint">
            Shown in the version list; the other file stays the one that plays first.
          </p>
        </div>
        <label :if={Enum.any?(@modal.meets, &(&1["in"] == "library"))} class="choice">
          <input type="radio" name="as" value="replace" checked={@modal.as == "replace"} />
          <span class="choice__name">Instead of the file in the library</span>
          <span class="small muted">It goes to the trash</span>
        </label>
        <div :if={@modal.as == "replace"} class="choice__more">
          <label :if={Enum.count(@modal.meets, &(&1["in"] == "library")) > 1} class="field">
            <span class="small muted">Instead of</span>
            <select class="select" name="of">
              <option
                :for={m <- @modal.meets}
                :if={m["in"] == "library"}
                value={m["ref"]}
                selected={m["ref"] == @modal.of}
              >
                {Path.basename(m["path"])}
              </option>
            </select>
          </label>
          <p class="field__hint">Its subtitles follow this file.</p>
        </div>
      </div>
    </div>
    """
  end

  # "This episode already has a file:"
  defp meets_note([_], what), do: "This #{what} already has a file:"
  defp meets_note(meets, what), do: "This #{what} already has #{length(meets)} files:"

  # "E05 · Pepper"
  defp episode_option(e),
    do:
      ["E#{Cinema.Naming.pad(e.episode_number)}", e.name]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

  defp target_name(targets, n), do: Enum.find_value(targets, fn {t, name} -> t == n && name end)

  defp extra_kinds, do: ["other" | Enum.sort(Import.extra_kinds() -- ["other"])]

  defp extra_preview(%{item: item, file: file, extra: kind, title: title, season: season}) do
    season_dir =
      case Integer.parse(to_string(season)) do
        {n, ""} when item.library.kind == "shows" -> Cinema.Naming.season_dir(n)
        _ -> nil
      end

    [
      season_dir,
      Cinema.Naming.extra_dir(kind),
      Cinema.Naming.extra_file(title, Path.extname(file["path"]))
    ]
    |> Enum.reject(&is_nil/1)
    |> Path.join()
  end

  attr :path, :string, default: nil

  defp poster(%{path: nil} = assigns), do: ~H|<span class="poster-blank"></span>|
  defp poster(assigns), do: ~H|<img src={"/images/w342#{@path}"} alt="" loading="lazy" />|

  defp unmatched(item), do: Enum.filter(item.files, &(&1["status"] == "unmatched"))

  defp held_file(item, path),
    do: Enum.find(item.files, &(&1["path"] == path)) || %{"path" => path}

  defp first_title(item) do
    Enum.find_value(item.files, fn f ->
      f["status"] == "unmatched" && get_in(f, ["guess", "title"])
    end)
  end

  defp guess_label(nil), do: nil

  defp guess_label(guess) do
    episode =
      case guess do
        %{"season" => s, "episodes" => [e | _]} when is_integer(s) ->
          "S#{Cinema.Naming.pad(s)}E#{Cinema.Naming.pad(e)}"

        %{"absolute" => n} when is_integer(n) ->
          "episode #{n}"

        _ ->
          nil
      end

    ["Read as:", guess["title"], guess["year"] && "(#{guess["year"]})", episode]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp status_label("needs_match"), do: "Needs a match"
  defp status_label("duplicate"), do: "Already in the library"
  defp status_label("failed"), do: "Failed"
  defp status_label("waiting"), do: "Waiting"
  defp status_label("processing"), do: "Importing"
  defp status_label("done"), do: "Imported"
  defp status_label("discarded"), do: "Discarded"

  # What a finished import brought in: "2 videos, 3 subtitles, 1 extra",
  # leaving out what it had none of (a release of subtitles alone has no
  # videos). Imports from before subtitles were counted show none.
  defp summary(%{status: "done", result: %{"videos" => _} = result}) do
    [{"videos", "video"}, {"subtitles", "subtitle"}, {"extras", "extra"}]
    |> Enum.map(fn {key, word} -> {result[key] || 0, word} end)
    |> Enum.filter(fn {count, _} -> count > 0 end)
    |> Enum.map_join(", ", fn {count, word} -> "#{count} #{plural(count, word)}" end)
    |> case do
      "" -> status_label("done")
      text -> text
    end
  end

  defp summary(item), do: item.message || status_label(item.status)

  defp plural(1, word), do: word
  defp plural(_, word), do: word <> "s"

  # A matched season's videos: `8 episodes`, or `8 episodes, 1 extra`.
  defp season_count(rows) do
    {extras, episodes} = Enum.split_with(rows, & &1.file["extra"])

    [{length(episodes), "episode"}, {length(extras), "extra"}]
    |> Enum.reject(&(elem(&1, 0) == 0))
    |> Enum.map_join(", ", fn {n, word} -> "#{n} #{plural(n, word)}" end)
  end

  # ---- Libraries tab

  defp libraries_tab(assigns) do
    ~H"""
    <section class="section">
      <div class="section__head">
        <h2>
          Libraries
          <span :if={@usage.ok?} class="count">{size(Enum.sum(Map.values(@usage.result)))}</span>
        </h2>
      </div>
      <p class="muted" style="margin-bottom: var(--space-3)">
        In this order on Home. Each library keeps its files in its own folder of the Media directory,
        and imports what's dropped into its inbox.
      </p>
      <ul class="rows">
        <li :for={{library, index} <- Enum.with_index(@libraries)} class="row--library">
          <div>
            <form
              :if={@renaming == library.id}
              class="form-row"
              phx-submit="save_name"
              phx-value-id={library.id}
            >
              <input class="input" name="name" value={library.name} aria-label="Name" autofocus />
              <button class="button button--primary">Save</button>
              <button type="button" class="link-button" phx-click="cancel_rename">Cancel</button>
            </form>
            <span :if={@renaming != library.id} class="lead">{library.name}</span>
          </div>
          <span class="muted">{kind_label(library.kind)}</span>
          <span class="num">{@usage.ok? && size(@usage.result[library.id])}</span>
          <span class="small">
            <span class="num">{Config.display_path(Libraries.dir(library))}</span><br />
            <span class="muted num">{Config.display_path(Libraries.inbox(library))}</span>
          </span>
          <span class="row__actions">
            <button
              type="button"
              class="button"
              phx-click="move"
              phx-value-id={library.id}
              phx-value-direction="up"
              disabled={index == 0}
            >
              Up
            </button>
            <button
              type="button"
              class="button"
              phx-click="move"
              phx-value-id={library.id}
              phx-value-direction="down"
              disabled={index == length(@libraries) - 1}
            >
              Down
            </button>
            <button type="button" class="button" phx-click="rename" phx-value-id={library.id}>Rename</button>
            <button
              type="button"
              class="button"
              phx-click="remove"
              phx-value-id={library.id}
              data-confirm={"Remove #{library.name} from Cinema? Its folders and files stay in the Media directory."}
            >
              Remove
            </button>
          </span>
        </li>
      </ul>
    </section>

    <section class="section">
      <h2 class="section__head">New library</h2>
      <.form
        for={@form}
        id="new-library"
        class="form-row"
        phx-change="validate_library"
        phx-submit="create_library"
      >
        <label class="field" style="flex: 1">
          <span class="small muted">Name, also the folder's name</span>
          <input class="input" name={@form[:name].name} value={@form[:name].value} />
          <.errors field={@form[:name]} />
        </label>
        <label class="field">
          <span class="small muted">Kind</span>
          <select class="select" name={@form[:kind].name}>
            {Phoenix.HTML.Form.options_for_select(
              [{"Movies", "movies"}, {"TV shows", "shows"}],
              @form[:kind].value
            )}
          </select>
        </label>
        <button class="button button--primary">Create</button>
      </.form>
    </section>
    """
  end

  defp kind_label("movies"), do: "Movies"
  defp kind_label("shows"), do: "TV shows"

  attr :field, Phoenix.HTML.FormField, required: true

  defp errors(assigns) do
    ~H"""
    <span
      :for={{msg, _} <- if(Phoenix.Component.used_input?(@field), do: @field.errors, else: [])}
      class="field__error"
    >
      {msg}
    </span>
    """
  end

  # ---- Trash tab

  defp trash_tab(assigns) do
    ~H"""
    <section class="section">
      <div class="section__head">
        <h2>
          Trash
          <span :if={@entries != []} class="count">{size(Enum.sum_by(@entries, & &1.size))}</span>
        </h2>
        <button
          :if={@entries != []}
          type="button"
          class="button"
          phx-click="empty_trash"
          data-confirm="Delete everything in the trash for good?"
        >
          Empty trash
        </button>
      </div>
      <p class="muted" style="margin-bottom: var(--space-3)">
        Removed titles, replaced files and leftovers from imports, in <span class="num">Inbox/.trash</span>.
        Each is deleted after {@days} days. Moving one back puts it in its library's inbox, which imports it again.
      </p>
      <p :if={@entries == []} class="muted">Empty.</p>
      <div :for={entry <- @entries} class="video">
        <div>
          <p>
            <time class="num">{Calendar.strftime(entry.trashed_at, "%Y-%m-%d %H:%M")}</time>
            <span class="muted">{entry.library}</span>
          </p>
          <p class="small muted">
            {length(entry.files)} {if length(entry.files) == 1, do: "file", else: "files"} · {size(
              entry.size
            ) || "0 kB"}
          </p>
        </div>
        <div class="stack">
          <ul class="small">
            <li :for={file <- Enum.take(entry.files, 6)} class="video__path">{file}</li>
            <li :if={length(entry.files) > 6} class="muted">and {length(entry.files) - 6} more</li>
          </ul>
          <div class="actions" style="margin-top: 0">
            <button
              :if={entry.library}
              type="button"
              class="button"
              phx-click="restore"
              phx-value-name={entry.name}
            >
              Move back to the inbox
            </button>
            <button
              type="button"
              class="button"
              phx-click="delete_entry"
              phx-value-name={entry.name}
              data-confirm="Delete these files for good?"
            >
              Delete
            </button>
          </div>
        </div>
      </div>
    </section>
    """
  end

  # ---- Settings tab

  defp settings_tab(assigns) do
    ~H"""
    <.form for={@form} id="settings" phx-change="validate_settings" phx-submit="save_settings">
      <section class="section section--aside">
        <h2 class="section__head">Playback</h2>
        <div class="form-grid">
          <.setting
            field={@form[:audio_languages]}
            label="Audio languages"
            hint="In order of preference, e.g. en, ja"
            list
          />
          <.setting
            field={@form[:subtitle_languages]}
            label="Subtitle languages"
            hint="In order of preference; empty shows none"
            list
          />
          <.setting
            field={@form[:autoplay_seconds]}
            label="Next episode after"
            hint="Seconds; 0 doesn't play the next one"
          />
          <.setting
            field={@form[:max_sessions]}
            label="Videos playing at once"
            hint="Each may use a transcoder"
          />
        </div>
      </section>

      <section class="section section--aside">
        <h2 class="section__head">Transcoding</h2>
        <div class="form-grid">
          <label class="field">
            <span class="small muted">Hardware encoding</span>
            <select class="select" name={@form[:hwaccel].name}>
              {Phoenix.HTML.Form.options_for_select(
                [
                  {"Automatic", "auto"},
                  {"VAAPI", "vaapi"},
                  {"Quick Sync (QSV)", "qsv"},
                  {"None (CPU)", "none"}
                ],
                @form[:hwaccel].value
              )}
            </select>
          </label>
          <.setting field={@form[:hwaccel_device]} label="Device" hint="The GPU's render node" />
          <.setting field={@form[:ffmpeg_path]} label="ffmpeg" hint="A name on PATH, or a full path" />
          <.setting
            field={@form[:ffprobe_path]}
            label="ffprobe"
            hint="A name on PATH, or a full path"
          />
        </div>
      </section>

      <section class="section section--aside">
        <h2 class="section__head">Inboxes</h2>
        <div class="form-grid">
          <.setting
            field={@form[:stability_seconds]}
            label="Wait before importing"
            hint="Seconds a release must stay unchanged"
          />
          <.setting
            field={@form[:rescan_minutes]}
            label="Look at the inboxes every"
            hint="Minutes, besides noticing changes right away"
          />
          <.setting field={@form[:trash_days]} label="Empty the trash after" hint="Days" />
        </div>
      </section>

      <div class="form-end">
        <button class="button button--primary">Save settings</button>
      </div>
    </.form>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :list, :boolean, default: false

  defp setting(assigns) do
    ~H"""
    <label class="field">
      <span class="small muted">{@label}</span>
      <input
        class="input"
        name={@field.name <> if(@list, do: "[]", else: "")}
        value={display(@field.value)}
      />
      <span :if={@hint} class="field__hint">{@hint}</span>
      <.errors field={@field} />
    </label>
    """
  end

  defp display(list) when is_list(list), do: Enum.join(list, ", ")
  defp display(value), do: value

  # ---- Status tab

  defp status_tab(assigns) do
    ~H"""
    <section class="section section--aside">
      <h2 class="section__head">Service</h2>
      <dl>
        <.spec label="Version" value={@status.version} />
        <.spec label="Config file" value={@status.config_path} />
        <.spec label="Config version" value={@status.config_version} />
      </dl>
    </section>

    <section class="section section--aside">
      <h2 class="section__head">Storage</h2>
      <dl>
        <.spec
          :for={
            {key, label} <- [
              media_dir: "Media",
              main_db: "Database",
              metadata_db: "Metadata",
              images: "Images",
              cache: "Cache"
            ]
          }
          label={label}
          value={@status[key]}
          size={@usage.ok? && size(@usage.result[key])}
        />
      </dl>
    </section>

    <section class="section section--aside">
      <h2 class="section__head">Secrets</h2>
      <dl>
        <.spec
          :for={{name, set?} <- @status.secrets}
          label={name}
          value={if set?, do: "Set", else: "Not set"}
          muted={!set?}
        />
      </dl>
    </section>

    <section class="section section--aside">
      <h2 class="section__head">Tools</h2>
      <dl>
        <.spec :for={{label, value} <- @status.transcoding} label={label} value={value} />
        <.spec
          :for={{tool, path} <- @status.tools}
          label={tool}
          value={path || "Not found"}
          muted={!path}
        />
      </dl>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :muted, :boolean, default: false
  attr :size, :any, default: nil, doc: "the space it takes, under the value"

  defp spec(assigns) do
    ~H"""
    <div class="spec">
      <dt class="muted">{@label}</dt>
      <dd class={[is_integer(@value) && "num", @muted && "muted"]}>{@value}</dd>
      <dd :if={@size} class="small muted num">{@size}</dd>
    </div>
    """
  end
end
