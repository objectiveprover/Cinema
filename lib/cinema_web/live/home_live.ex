defmodule CinemaWeb.HomeLive do
  @moduledoc """
  Home: a band split in two (shows to continue on the left, movies to watch
  on the right), then each library's newest titles in the Home order.
  """
  use CinemaWeb, :live_view

  alias Cinema.{Catalog, Libraries, Progress}

  @per_library 12

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Cinema.PubSub, "library")
      Phoenix.PubSub.subscribe(Cinema.PubSub, "progress")
    end

    {:ok, socket |> assign(:page_title, "Home") |> load()}
  end

  @impl true
  def handle_info(message, socket)
      when message in [:library_changed, :progress_changed, :libraries_changed],
      do: {:noreply, load(socket)}

  defp load(socket) do
    sections =
      for library <- Libraries.list() do
        titles = Catalog.latest(library, @per_library)

        %{
          library: library,
          titles: titles,
          total: Catalog.count(library),
          progress: progress(library, titles)
        }
      end

    assign(socket,
      continue: Progress.continue_watching(6),
      movies: Progress.recommended_movies(6),
      sections: sections,
      empty?: Enum.all?(sections, &(&1.total == 0))
    )
  end

  defp progress(%{kind: "movies"}, titles),
    do: Progress.for_items("movie", Enum.map(titles, & &1.id))

  defp progress(_library, _titles), do: %{}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav}>
      <section :if={@empty?} class="split empty">
        <div class="pane">
          <h1 class="display">Cinema</h1>
        </div>
        <div class="pane">
          <p class="lead">Nothing here yet.</p>
          <p class="muted">
            Drop movies into <span class="num">Inbox/Movies</span>
            and shows into <span class="num">Inbox/TV Shows</span>
            in the Media directory. They appear here once they're imported.
          </p>
        </div>
      </section>

      <h1 :if={not @empty?} class="visually-hidden">Home</h1>

      <div :if={not @empty?} class="split">
        <section class="pane" aria-labelledby="continue">
          <h2 id="continue" class="section__head">Continue watching</h2>
          <p :if={@continue == []} class="muted">
            Shows you start watching appear here, at the episode to watch next.
          </p>
          <.link :for={entry <- @continue} navigate={episode_href(entry)} class="continue">
            <.art
              path={entry.episode.still_path || entry.show.backdrop_path}
              size="w780"
              shape={:wide}
            />
            <div>
              <p class="continue__show">{entry.show.name}</p>
              <p class="continue__episode">
                <span class="num">{code(entry.episode.season_number, [entry.episode.episode_number])}</span>
                <span :if={entry.episode.name}> · {entry.episode.name}</span>
              </p>
              <.progress :if={entry.progress} progress={entry.progress} />
              <p :if={!entry.progress} class="small muted">Next episode</p>
            </div>
          </.link>
        </section>

        <section class="pane" aria-labelledby="to-watch">
          <h2 id="to-watch" class="section__head">Movies to watch</h2>
          <p :if={@movies == []} class="muted">Movies you haven't watched appear here.</p>
          <div :if={@movies != []} class="tiles tiles--3">
            <.tile :for={pick <- @movies} title={pick.movie} progress={pick.progress} />
          </div>
        </section>
      </div>

      <section :for={section <- @sections} :if={section.total > 0} class="section">
        <div class="section__head">
          <h2>{section.library.name}</h2>
          <.link navigate={~p"/library/#{section.library.slug}"} class="more">
            View all <span class="num">{section.total}</span>
          </.link>
        </div>
        <div class="tiles">
          <.tile :for={title <- section.titles} title={title} progress={section.progress[title.id]} />
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp episode_href(%{show: show, episode: e}),
    do: ~p"/shows/#{show.id}/s/#{e.season_number}/e/#{e.episode_number}"
end
