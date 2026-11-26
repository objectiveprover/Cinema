defmodule CinemaWeb.LibraryLive do
  @moduledoc """
  All titles of a library, with sort, genre, search and unwatched filters.
  The filters live in the URL, so a filtered view can be bookmarked.
  """
  use CinemaWeb, :live_view

  alias Cinema.{Catalog, Libraries, Progress}

  @sorts [{"Title", "title"}, {"Year", "year"}, {"Recently added", "added"}]

  @impl true
  def mount(%{"slug" => slug}, _session, socket) do
    case Libraries.get_by_slug(slug) do
      nil ->
        {:ok, socket |> put_flash(:error, "There's no such library.") |> push_navigate(to: ~p"/")}

      library ->
        if connected?(socket) do
          Phoenix.PubSub.subscribe(Cinema.PubSub, "library")
          Phoenix.PubSub.subscribe(Cinema.PubSub, "progress")
        end

        {:ok, assign(socket, library: library, page_title: library.name, sorts: @sorts)}
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    filters = Map.take(params, ~w(sort genre q unwatched))
    {:noreply, socket |> assign(:filters, filters) |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    query =
      params
      |> Map.take(~w(sort genre q unwatched))
      |> Enum.reject(fn {k, v} -> v in ["", nil] or (k == "sort" and v == "title") end)
      |> Map.new()

    {:noreply,
     push_patch(socket, to: ~p"/library/#{socket.assigns.library.slug}?#{query}", replace: true)}
  end

  @impl true
  def handle_info(message, socket) when message in [:library_changed, :progress_changed],
    do: {:noreply, load(socket)}

  defp load(%{assigns: %{library: library, filters: filters}} = socket) do
    titles = Catalog.browse(library, filters)

    progress =
      if library.kind == "movies",
        do: Progress.for_items("movie", Enum.map(titles, & &1.id)),
        else: %{}

    assign(socket,
      titles: titles,
      progress: progress,
      genres: Catalog.genres(library),
      total: Catalog.count(library)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav}>
      <div class="masthead">
        <h1 class="title">{@library.name}</h1>
        <span class="masthead__year">{@total}</span>
      </div>

      <section class="rule-2" style="padding-top: var(--space-3)">
        <form id="filters" class="filters" phx-change="filter" phx-submit="filter">
          <label class="field filters__search">
            <span class="small muted">Search</span>
            <input
              class="input"
              type="search"
              name="q"
              value={@filters["q"]}
              phx-debounce="200"
              autocomplete="off"
            />
          </label>
          <label class="field">
            <span class="small muted">Genre</span>
            <select class="select" name="genre">
              {Phoenix.HTML.Form.options_for_select([{"All", ""} | @genres], @filters["genre"] || "")}
            </select>
          </label>
          <label class="field">
            <span class="small muted">Sort by</span>
            <select class="select" name="sort">
              {Phoenix.HTML.Form.options_for_select(@sorts, @filters["sort"] || "title")}
            </select>
          </label>
          <label class="check">
            <input type="checkbox" name="unwatched" value="1" checked={@filters["unwatched"] == "1"} />
            <span>Unwatched only</span>
          </label>
        </form>

        <p :if={@total == 0} class="muted">
          Nothing yet. Drop files into <span class="num">Inbox/{@library.dir_name}</span>
          in the Media directory to import them.
        </p>
        <p :if={@total > 0 and @titles == []} class="muted">Nothing matches.</p>

        <div class="tiles tiles--browse">
          <.tile :for={title <- @titles} title={title} progress={@progress[title.id]} />
        </div>
      </section>
    </Layouts.app>
    """
  end
end
