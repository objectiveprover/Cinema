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
        <p class="masthead__end">
          <span class="masthead__year">{@total}</span>
          <span class="label">{if @total == 1, do: "Title", else: "Titles"}</span>
        </p>
      </div>

      <form id="filters" class="filters" phx-change="filter" phx-submit="filter">
        <label class="filter filters__search">
          <span class="label">Search</span>
          <input
            class="filter__input"
            type="search"
            name="q"
            value={@filters["q"]}
            phx-debounce="200"
            autocomplete="off"
          />
          <span
            id="search-caret"
            class="caret"
            phx-hook=".SearchCaret"
            phx-update="ignore"
            aria-hidden="true"
          ></span>
        </label>
        <label class="filter">
          <span class="label">Genre</span>
          <select class="filter__input" name="genre">
            {Phoenix.HTML.Form.options_for_select([{"All", ""} | @genres], @filters["genre"] || "")}
          </select>
        </label>
        <label class="filter">
          <span class="label">Sort by</span>
          <select class="filter__input" name="sort">
            {Phoenix.HTML.Form.options_for_select(@sorts, @filters["sort"] || "title")}
          </select>
        </label>
        <label class="filter filter--check">
          <span class="label">Unwatched only</span>
          <input type="checkbox" name="unwatched" value="1" checked={@filters["unwatched"] == "1"} />
        </label>
      </form>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchCaret">
        // The search field's caret: a line that follows the real (hidden)
        // caret and fades in and out. A hidden copy of the text before the
        // caret, in the field's font, measures where it goes.
        export default {
          mounted() {
            this.input = this.el.parentElement.querySelector("input")
            this.mirror = document.createElement("span")
            this.mirror.className = "caret__mirror"
            this.el.appendChild(this.mirror)
            this.place = () => requestAnimationFrame(() => this.update())
            this.restart = () => {
              this.el.classList.remove("caret--on")
              void this.el.offsetWidth
              this.place()
            }
            this.onSelection = () => { if (document.activeElement === this.input) this.place() }
            for (const event of ["focus", "blur", "click", "keyup", "select", "scroll"])
              this.input.addEventListener(event, this.place)
            this.input.addEventListener("input", this.restart)
            this.input.addEventListener("keydown", this.restart)
            document.addEventListener("selectionchange", this.onSelection)
          },
          destroyed() {
            document.removeEventListener("selectionchange", this.onSelection)
          },
          update() {
            const {input, mirror, el} = this
            const style = getComputedStyle(input)
            for (const p of ["fontFamily", "fontSize", "fontWeight", "letterSpacing", "fontFeatureSettings"])
              mirror.style[p] = style[p]
            mirror.textContent = input.value.slice(0, input.selectionStart ?? input.value.length)
            const x = input.offsetLeft + mirror.getBoundingClientRect().width - input.scrollLeft
            const height = parseFloat(style.fontSize) * 1.15
            el.style.height = `${height}px`
            el.style.transform =
              `translate(${Math.min(x, input.offsetLeft + input.clientWidth)}px, ` +
              `${input.offsetTop + (input.offsetHeight - height) / 2}px)`
            const on = document.activeElement === input && input.selectionStart === input.selectionEnd
            el.classList.toggle("caret--on", on)
          }
        }
      </script>

      <section class="section section--tiles">
        <p :if={@total == 0} class="muted">
          Nothing yet. Drop files into <span class="num">Inbox/{@library.dir_name}</span>
          in the Media directory to import them.
        </p>
        <p :if={@total > 0 and @titles == []} class="muted">Nothing matches.</p>

        <div :if={@titles != []} class="tiles tiles--browse">
          <.tile :for={title <- @titles} title={title} progress={@progress[title.id]} />
        </div>
      </section>
    </Layouts.app>
    """
  end
end
