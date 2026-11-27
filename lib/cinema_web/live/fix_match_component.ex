defmodule CinemaWeb.FixMatchComponent do
  @moduledoc """
  Fix match: search TMDB for the right title and move the files over to
  it. Tells the page with `{:fixed, title}` when done. `bare` leaves out
  its heading, for a popup that has its own.
  """
  use CinemaWeb, :live_component

  alias Cinema.Catalog.{Manage, Movie}
  alias Cinema.Import

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    {:ok,
     socket
     |> assign_new(:results, fn -> nil end)
     |> assign_new(:busy, fn -> false end)
     |> assign_new(:bare, fn -> false end)}
  end

  @impl true
  def handle_event("search", %{"query" => query, "year" => year}, socket) do
    kind = if match?(%Movie{}, socket.assigns.title), do: "movies", else: "shows"

    year =
      case Integer.parse(year) do
        {y, ""} -> y
        _ -> nil
      end

    case Import.search(kind, String.trim(query), year) do
      {:ok, results} -> {:noreply, assign(socket, :results, Enum.take(results, 8))}
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("use", %{"tmdb_id" => tmdb_id}, socket) do
    case Manage.fix_match(socket.assigns.title, String.to_integer(tmdb_id)) do
      {:ok, title} ->
        send(self(), {:fixed, title})
        {:noreply, socket}

      {:error, message} ->
        {:noreply,
         assign(socket, :error, if(is_binary(message), do: message, else: inspect(message)))}
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign_new(assigns, :error, fn -> nil end)

    ~H"""
    <section class={!@bare && "panel rule-3"} id={@id}>
      <h2 :if={!@bare} class="head section__head">Fix match</h2>
      <p :if={!@bare} class="muted" style="margin-bottom: var(--space-2)">
        Choose the right title. Its information replaces this one's, and the files are renamed to match.
      </p>
      <form class="form-row" phx-submit="search" phx-target={@myself}>
        <label class="field" style="flex: 1">
          <span class="small muted">Title</span>
          <input class="input" name="query" value={CinemaWeb.MediaComponents.name(@title)} />
        </label>
        <label class="field">
          <span class="small muted">Year</span>
          <input class="input input--short" name="year" inputmode="numeric" />
        </label>
        <button class="button">Search</button>
      </form>
      <p :if={@error} class="field__error" style="margin-top: var(--space-2)">{@error}</p>
      <p :if={@results == []} class="muted" style="margin-top: var(--space-2)">Nothing found.</p>
      <div :if={@results not in [nil, []]} class="candidates" style="margin-top: var(--space-2)">
        <div :for={c <- @results} class="candidate">
          <.art path={c.poster_path} size="w342" />
          <span>
            {c.title} <span class="muted num">{c.year}</span>
            <span :if={c.tmdb_id == @title.tmdb_id} class="tag tag--muted">Current</span>
          </span>
          <button
            type="button"
            class="button"
            phx-click="use"
            phx-value-tmdb_id={c.tmdb_id}
            phx-target={@myself}
            phx-disable-with="Moving files…"
          >
            Use this
          </button>
        </div>
      </div>
    </section>
    """
  end
end
