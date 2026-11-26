defmodule CinemaWeb.ConfigLive do
  @moduledoc """
  The Config page: imports waiting for the user, libraries, settings and the
  service's status, one tab each.
  """
  use CinemaWeb, :live_view

  alias Cinema.{Config, Import, Libraries, Paths, Settings, Trash}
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

    {:ok, assign(socket, page_title: "Config", tabs: @tabs, searches: %{}, renaming: nil)}
  end

  @impl true
  def handle_params(params, _url, socket) do
    tab =
      Enum.find_value(@tabs, :import, fn {key, _} ->
        if Atom.to_string(key) == params["tab"], do: key
      end)

    {:noreply, socket |> assign(:tab, tab) |> load(tab)}
  end

  defp load(socket, :import),
    do: assign(socket, held: Import.held(), active: Import.active(), recent: Import.recent())

  defp load(socket, :libraries),
    do: assign(socket, libraries: Libraries.list(), new_library: to_form(Libraries.change()))

  defp load(socket, :trash),
    do: assign(socket, trash: Trash.list(), trash_days: Settings.get(:trash_days))

  defp load(socket, :settings),
    do: assign(socket, settings: to_form(Settings.change(), as: :settings))

  defp load(socket, :status), do: assign(socket, status: status())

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

    case Import.search(item.library.kind, String.trim(query), parse_year(year)) do
      {:ok, results} ->
        {:noreply, update(socket, :searches, &Map.put(&1, item.id, Enum.take(results, 8)))}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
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

  def handle_event("episode", %{"id" => id, "path" => path} = params, socket) do
    item = Import.get!(id)
    Import.choose(item, path, Map.take(params, ~w(tmdb_id season episodes)))
    {:noreply, load(socket, :import)}
  end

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

  defp parse_year(text) do
    case Integer.parse(to_string(text)) do
      {y, ""} when y in 1880..2100 -> y
      _ -> nil
    end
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
      secrets: Cinema.Env.presence() |> Enum.sort(),
      tools:
        for key <- [:ffmpeg_path, :ffprobe_path] do
          name = Settings.get(key)
          {name, System.find_executable(name)}
        end,
      version: Application.spec(:cinema, :vsn) |> to_string(),
      encoder:
        case Cinema.Stream.Encoder.current() do
          :vaapi -> "VAAPI (#{Settings.get(:hwaccel_device)})"
          :qsv -> "Quick Sync"
          :software -> "CPU (libx264)"
        end
    }
  end

  # ---- Rendering ----------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav}>
      <h1 class="title page-title">Config</h1>
      <nav class="tabs" aria-label="Config sections">
        <.link
          :for={{key, label} <- @tabs}
          patch={~p"/config/#{key}"}
          aria-current={@tab == key && "page"}
        >
          {label}
          <span :if={key == :import and @tab == :import and @held != []} class="count">{length(@held)}</span>
        </.link>
      </nav>

      <.import_tab
        :if={@tab == :import}
        held={@held}
        active={@active}
        recent={@recent}
        searches={@searches}
      />
      <.libraries_tab
        :if={@tab == :libraries}
        libraries={@libraries}
        form={@new_library}
        renaming={@renaming}
      />
      <.trash_tab :if={@tab == :trash} entries={@trash} days={@trash_days} />
      <.settings_tab :if={@tab == :settings} form={@settings} />
      <.status_tab :if={@tab == :status} status={@status} />
    </Layouts.app>
    """
  end

  # ---- Import tab

  defp import_tab(assigns) do
    ~H"""
    <section class="section rule-2">
      <div class="section__head">
        <h2 class="head">Needs attention</h2>
        <button type="button" class="button" phx-click="scan">Scan now</button>
      </div>
      <p :if={@held == []} class="muted">
        Nothing. Files dropped into an inbox (<span class="num">Inbox/&lt;Library&gt;</span>) are imported once they stop changing.
      </p>
      <.release :for={item <- @held} item={item} results={@searches[item.id]} />
    </section>

    <section :if={@active != []} class="section rule-3">
      <h2 class="head section__head">In progress</h2>
      <ul class="rows">
        <li :for={item <- @active}>
          <span class="video__path">{item.inbox_path}</span>
          <span class="small muted">{item.library.name} · {status_label(item.status)}</span>
        </li>
      </ul>
    </section>

    <section class="section rule-3">
      <h2 class="head section__head">Recent</h2>
      <p :if={@recent == []} class="muted">No imports yet.</p>
      <ul class="rows">
        <li :for={item <- @recent}>
          <span class="video__path">{item.inbox_path}</span>
          <span class="small muted">
            {item.library.name} · {summary(item)} ·
            <time class="num">{Calendar.strftime(item.updated_at, "%Y-%m-%d %H:%M")}</time>
          </span>
        </li>
      </ul>
    </section>
    """
  end

  attr :item, :map, required: true
  attr :results, :list, default: nil

  defp release(assigns) do
    ~H"""
    <article class="release rule-4" id={"release-#{@item.id}"}>
      <div class="release__head">
        <h3 class="release__name">{@item.inbox_path}</h3>
        <span class="small">
          <span class="tag">{status_label(@item.status)}</span>
          <span class="muted">{@item.library.name}</span>
        </span>
      </div>
      <p :if={@item.message} class="stack">{@item.message}</p>

      <div :if={@item.status == "failed"} class="form-row" style="margin-top: var(--space-2)">
        <button type="button" class="button" phx-click="retry" phx-value-id={@item.id}>Try again</button>
      </div>

      <div :if={@item.status == "duplicate"} class="form-row" style="margin-top: var(--space-2)">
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

      <div :for={file <- @item.files} class="video">
        <div>
          <p class="video__path">{file["path"]}</p>
          <p class="small muted">{guess_label(file["guess"])}</p>
          <p :if={file["label"]} class="small muted">{file["label"]}</p>
        </div>
        <div class="stack">
          <p :if={file["status"] == "matched"}>
            <span class="tag tag--muted">Matched</span> {file["match"]}
          </p>
          <p :if={file["status"] == "duplicate"}>{file["match"]}</p>
          <p :if={file["reason"]}>{file["reason"]}</p>
          <div :if={file["existing"] not in [nil, []]} class="small">
            <p class="label">Already in the library</p>
            <p :for={e <- file["existing"]} class="video__path">
              {e["path"]} <span class="muted">{e["label"]}</span>
            </p>
          </div>
          <.candidates
            :if={file["status"] == "unmatched" and file["candidates"] not in [nil, []]}
            item={@item}
            path={file["path"]}
            candidates={file["candidates"]}
          />
          <.episode_form
            :if={
              file["status"] == "unmatched" and @item.library.kind == "shows" and
                file["tmdb_id"] != nil
            }
            item={@item}
            file={file}
          />
        </div>
      </div>

      <div :if={@item.status == "needs_match"} class="video">
        <div>
          <p class="label">Search TMDB</p>
          <p class="small muted">
            {if @item.library.kind == "shows",
              do: "The show you pick is used for every video above that isn't matched.",
              else: "Pick the movie for the videos above."}
          </p>
        </div>
        <div class="stack">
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
          <.results :if={@results} item={@item} results={@results} />
        </div>
      </div>
    </article>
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

  defp results(assigns) do
    ~H"""
    <p :if={@results == []} class="muted">Nothing found.</p>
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

  defp episode_form(assigns) do
    ~H"""
    <form class="form-row" phx-submit="episode" phx-value-id={@item.id}>
      <input type="hidden" name="path" value={@file["path"]} />
      <input type="hidden" name="tmdb_id" value={@file["tmdb_id"]} />
      <label class="field">
        <span class="small muted">Season</span>
        <input
          class="input input--short"
          name="season"
          inputmode="numeric"
          value={@file["guess"]["season"]}
        />
      </label>
      <label class="field">
        <span class="small muted">Episode</span>
        <input
          class="input input--short"
          name="episodes"
          placeholder="3 or 3-4"
          value={Enum.join(@file["guess"]["episodes"] || [], "-")}
        />
      </label>
      <button class="button">Use</button>
    </form>
    """
  end

  attr :path, :string, default: nil

  defp poster(%{path: nil} = assigns), do: ~H|<span class="poster-blank"></span>|
  defp poster(assigns), do: ~H|<img src={"/images/w342#{@path}"} alt="" loading="lazy" />|

  defp unmatched(item), do: Enum.filter(item.files, &(&1["status"] == "unmatched"))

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

  defp summary(%{status: "done", result: %{"videos" => videos} = result}) do
    extras = result["extras"] || 0

    "#{videos} #{plural(videos, "video")}" <>
      if(extras > 0, do: ", #{extras} #{plural(extras, "extra")}", else: "")
  end

  defp summary(item), do: item.message || status_label(item.status)

  defp plural(1, word), do: word
  defp plural(_, word), do: word <> "s"

  # ---- Libraries tab

  defp libraries_tab(assigns) do
    ~H"""
    <section class="section rule-2">
      <div class="section__head">
        <h2 class="head">Libraries</h2>
      </div>
      <p class="muted" style="margin-bottom: var(--space-3)">
        In this order on Home. Each library keeps its files in its own folder of the Media directory,
        and imports what's dropped into its inbox.
      </p>
      <ul>
        <li :for={{library, index} <- Enum.with_index(@libraries)} class="row row--library">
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

    <section class="section rule-3">
      <h2 class="head section__head">New library</h2>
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
    <section class="section rule-2">
      <div class="section__head">
        <h2 class="head">Trash</h2>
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
      <section class="section rule-2">
        <h2 class="head section__head">Playback</h2>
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

      <section class="section rule-3">
        <h2 class="head section__head">Transcoding</h2>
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

      <section class="section rule-3">
        <h2 class="head section__head">Inboxes</h2>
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

      <div class="section">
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
    <section class="section rule-2">
      <dl class="specs">
        <div class="specs__group rule-4">
          <h3 class="label">Service</h3>
          <.spec label="Version" value={@status.version} />
          <.spec label="Config file" value={@status.config_path} />
          <.spec label="Config version" value={@status.config_version} />
        </div>

        <div class="specs__group rule-4">
          <h3 class="label">Storage</h3>
          <.spec label="Media" value={@status.media_dir} />
          <.spec label="Database" value={@status.main_db} />
          <.spec label="Metadata" value={@status.metadata_db} />
          <.spec label="Images" value={@status.images} />
        </div>

        <div class="specs__group rule-4">
          <h3 class="label">Secrets</h3>
          <.spec
            :for={{name, set?} <- @status.secrets}
            label={name}
            value={if set?, do: "Set", else: "Not set"}
            muted={!set?}
          />
        </div>

        <div class="specs__group rule-4">
          <h3 class="label">Tools</h3>
          <.spec label="Transcoding with" value={@status.encoder} />
          <.spec
            :for={{tool, path} <- @status.tools}
            label={tool}
            value={path || "Not found"}
            muted={!path}
          />
        </div>
      </dl>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :muted, :boolean, default: false

  defp spec(assigns) do
    ~H"""
    <div class="spec">
      <dt class="small muted">{@label}</dt>
      <dd class={[is_integer(@value) && "num", @muted && "muted"]}>{@value}</dd>
    </div>
    """
  end
end
