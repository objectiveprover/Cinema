defmodule CinemaWeb.SubtitlesComponent do
  @moduledoc """
  Find subtitles: the video's subtitle tracks, and a search of
  OpenSubtitles for more. A downloaded one is offered the next time the
  video starts playing.
  """
  use CinemaWeb, :live_component

  alias Cinema.{OpenSubtitles, Settings, Subtitles}

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:results, fn -> nil end)
      |> assign_new(:error, fn -> nil end)
      |> assign_new(:languages, fn -> Enum.join(Settings.get(:subtitle_languages), ", ") end)

    {:ok, assign(socket, tracks: Subtitles.tracks(assigns.file))}
  end

  @impl true
  def handle_event("search", %{"languages" => languages} = params, socket) do
    codes = languages |> String.split(~r/[\s,]+/, trim: true) |> Enum.map(&String.downcase/1)
    codes = if codes == [], do: ["en"], else: codes

    case OpenSubtitles.search(socket.assigns.file, codes, force: params["again"] == "true") do
      {:ok, results} ->
        {:noreply,
         assign(socket, results: Enum.take(results, 12), error: nil, languages: languages)}

      {:error, message} ->
        {:noreply, assign(socket, error: message, results: nil)}
    end
  end

  def handle_event("download", %{"file_id" => id}, socket) do
    result = Enum.find(socket.assigns.results, &(to_string(&1.file_id) == id))

    case result && OpenSubtitles.download(socket.assigns.file, result) do
      {:ok, sub} ->
        send(self(), {:subtitles_saved, Path.basename(sub.path)})
        {:noreply, assign(socket, tracks: Subtitles.tracks(socket.assigns.file), error: nil)}

      {:error, message} ->
        {:noreply, assign(socket, :error, message)}

      nil ->
        {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="panel rule-3" id={@id}>
      <h2 class="head section__head">Subtitles</h2>
      <p :if={@tracks == []} class="muted">This video has no text subtitles yet.</p>
      <p :if={@tracks != []}>
        <span :for={track <- @tracks} class="tag tag--muted" style="margin-right: var(--space-1)">{track.name}</span>
      </p>

      <form
        class="form-row"
        style="margin-top: var(--space-3)"
        phx-submit="search"
        phx-target={@myself}
      >
        <label class="field" style="flex: 1">
          <span class="small muted">Languages on OpenSubtitles</span>
          <input class="input" name="languages" value={@languages} placeholder="en, es" />
        </label>
        <button class="button" name="again" value="false">Search</button>
        <button :if={@results} class="button" name="again" value="true">Search again</button>
      </form>

      <p :if={@error} class="field__error" style="margin-top: var(--space-2)">{@error}</p>
      <p :if={@results == []} class="muted" style="margin-top: var(--space-2)">Nothing found.</p>

      <ul :if={@results not in [nil, []]} class="list" style="margin-top: var(--space-2)">
        <li :for={r <- @results}>
          <span class="small">{Cinema.Languages.name(r.language)}</span>
          <span class="small">
            <span class="video__path">{r.release}</span>
            <span :if={r.hash_match} class="tag">Made for this file</span>
            <span :if={r.sdh} class="tag tag--muted">SDH</span>
            <span :if={r.forced} class="tag tag--muted">Forced</span>
          </span>
          <span class="small muted num">{r.downloads} downloads</span>
          <span class="end">
            <button
              type="button"
              class="button"
              phx-click="download"
              phx-value-file_id={r.file_id}
              phx-target={@myself}
              phx-disable-with="Downloading…"
            >
              Download
            </button>
          </span>
        </li>
      </ul>
    </section>
    """
  end
end
