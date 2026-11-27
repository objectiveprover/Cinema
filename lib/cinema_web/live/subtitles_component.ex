defmodule CinemaWeb.SubtitlesComponent do
  @moduledoc """
  The Subtitles popup's content, for the video in the player: its subtitles
  (the files stored next to it and the text tracks inside it) to pick the
  one on screen, and below them a search of OpenSubtitles for more.

  Picking one sends `player:subtitles` to the player, with a new stream for
  the file in case the track isn't in the one playing (a subtitle just
  downloaded), and tells the page with `{:subtitles_chosen, name}`. A
  download is saved next to the video and shown at once; the page hears
  `{:subtitles_saved, file_name, name}`.

  `showing` is the name of the track on screen (nil when off).
  """
  use CinemaWeb, :live_component

  alias Cinema.{OpenSubtitles, Settings, Subtitles}

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:showing, fn -> nil end)
      |> assign_new(:results, fn -> nil end)
      |> assign_new(:error, fn -> nil end)
      |> assign_new(:languages, fn -> Enum.join(Settings.get(:subtitle_languages), ", ") end)

    {:ok, assign(socket, tracks: Subtitles.tracks(assigns.file))}
  end

  @impl true
  def handle_event("show", %{"id" => ""}, socket), do: {:noreply, show(socket, nil)}

  def handle_event("show", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.tracks, &(&1.id == id)) do
      nil -> {:noreply, socket}
      track -> {:noreply, show(socket, track.name)}
    end
  end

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
    result = Enum.find(socket.assigns.results || [], &(to_string(&1.file_id) == id))

    case result && OpenSubtitles.download(socket.assigns.file, result) do
      {:ok, sub} ->
        tracks = Subtitles.tracks(socket.assigns.file)
        name = Enum.find_value(tracks, &(&1.id == "f#{sub.id}" && &1.name))
        send(self(), {:subtitles_saved, Path.basename(sub.path), name})

        {:noreply, socket |> assign(tracks: tracks, error: nil) |> push_show(name)}

      {:error, message} ->
        {:noreply, assign(socket, :error, message)}

      nil ->
        {:noreply, socket}
    end
  end

  defp show(socket, name) do
    send(self(), {:subtitles_chosen, name})
    push_show(socket, name)
  end

  defp push_show(socket, name),
    do:
      push_event(socket, "player:subtitles", %{
        label: name,
        src: CinemaWeb.PlayerComponents.stream_src(socket.assigns.file)
      })

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.modal_row label="On screen">
        <div class="picks">
          <.track_pick id="" name="Off" showing={@showing == nil} target={@myself} />
          <.track_pick
            :for={track <- @tracks}
            id={track.id}
            name={track.name}
            note={origin(track.source)}
            showing={@showing == track.name}
            target={@myself}
          />
        </div>
        <p :if={@tracks == []} class="field__hint">This video has no text subtitles yet.</p>
      </.modal_row>

      <.modal_row label="OpenSubtitles">
        <form class="form-row" phx-submit="search" phx-target={@myself}>
          <label class="field" style="flex: 1">
            <span class="small muted">Languages</span>
            <input class="input" name="languages" value={@languages} placeholder="en, es" />
          </label>
          <button class="button" name="again" value="false">Search</button>
          <button :if={@results} class="button" name="again" value="true">Search again</button>
        </form>

        <p :if={@error} class="field__error">{@error}</p>
        <p :if={@results == []} class="muted">Nothing found.</p>

        <ul :if={@results not in [nil, []]} class="list">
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
                class="link-button small"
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
      </.modal_row>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :note, :string, default: nil
  attr :showing, :boolean, required: true
  attr :target, :any, required: true

  defp track_pick(assigns) do
    ~H"""
    <button
      type="button"
      class="pick"
      phx-click="show"
      phx-value-id={@id}
      phx-target={@target}
      disabled={@showing}
      aria-pressed={to_string(@showing)}
    >
      <span>
        <span class="pick__name">{@name}</span>
        <span :if={@note} class="small muted">{@note}</span>
      </span>
      <span class="small muted">{if @showing, do: "Showing"}</span>
    </button>
    """
  end

  defp origin("embedded"), do: "In the video"
  defp origin("opensubtitles"), do: "From OpenSubtitles, next to the video"
  defp origin(_), do: "Next to the video"
end
