defmodule CinemaWeb.ShowLive do
  @moduledoc """
  A show, opened on an episode: the player on a black band, the episode,
  the show, and every episode of every season (those without a file
  greyed out). `/shows/:id` opens the episode to watch next. An episode
  with several versions plays the best, or the one picked with
  `?version=<id>`. `?extra=<id>` plays one of the show's extras instead
  (without recording progress).
  """
  use CinemaWeb, :live_view

  alias Cinema.{Catalog, Progress}
  alias Cinema.Catalog.{Manage, ShowKind}
  import CinemaWeb.MovieLive, only: [cell: 1, extra_label: 1, extra_link: 1]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {id, ""} ->
        case Catalog.get_show(id) do
          nil ->
            {:ok, not_found(socket)}

          show ->
            {:ok,
             socket
             |> assign(
               show: show,
               page_title: show.name,
               editing: nil,
               fixing: false,
               subtitling: false,
               subtitle_showing: nil,
               versioning: false,
               episode: nil,
               file: nil,
               extra: nil,
               playing: nil
             )
             |> subscribe()
             |> load()}
        end

      _ ->
        {:ok, not_found(socket)}
    end
  end

  defp not_found(socket),
    do: socket |> put_flash(:error, "That show isn't in the library.") |> push_navigate(to: ~p"/")

  defp subscribe(socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Cinema.PubSub, "library")
      Phoenix.PubSub.subscribe(Cinema.PubSub, "progress")
    end

    socket
  end

  defp load(%{assigns: %{show: show}} = socket) do
    case Catalog.get_show(show.id) do
      # Gone: removed or re-matched here (this page is already moving on),
      # or elsewhere (back to the library).
      nil ->
        if socket.assigns[:leaving] == true or socket.assigns.fixing,
          do: socket,
          else: push_navigate(socket, to: ~p"/library/#{socket.assigns.show.library.slug}")

      show ->
        versions = Catalog.episode_versions(show)
        seasons = Catalog.seasons(show, versions)
        ids = for s <- seasons, {e, _} <- s.episodes, do: e.id

        assign(socket,
          show: show,
          seasons: seasons,
          versions: versions,
          progress: Progress.for_items("episode", ids),
          extras: Catalog.show_extras(show)
        )
        |> leave_missing_extra()
    end
  end

  # The extra being played was removed: back to the episode.
  defp leave_missing_extra(%{assigns: %{extra: %{id: id}, extras: extras}} = socket) do
    if Enum.any?(extras, &(&1.id == id)),
      do: socket,
      else:
        push_patch(socket, to: here(socket.assigns.show, socket.assigns.episode), replace: true)
  end

  defp leave_missing_extra(socket), do: socket

  @impl true
  def handle_params(%{"season" => s, "episode" => e} = params, _url, socket) do
    with {s, ""} <- Integer.parse(s),
         {e, ""} <- Integer.parse(e),
         {episode, _best} <- find(socket.assigns.seasons, s, e),
         {:ok, extra} <- find_extra(socket.assigns.extras, params["extra"]) do
      {:noreply,
       socket
       |> cancel_countdown()
       |> assign(
         episode: episode,
         file: pick_file(socket, episode, params["version"]),
         page_title: "#{socket.assigns.show.name} #{code(s, [e])}"
       )
       |> play(extra, params["autoplay"] == "1")}
    else
      _ -> {:noreply, push_patch(socket, to: ~p"/shows/#{socket.assigns.show.id}", replace: true)}
    end
  end

  def handle_params(params, _url, socket) do
    show = socket.assigns.show

    case {Progress.next_episode(show), find_extra(socket.assigns.extras, params["extra"])} do
      {_, :error} ->
        {:noreply, push_patch(socket, to: ~p"/shows/#{show.id}", replace: true)}

      {nil, {:ok, extra}} ->
        {:noreply,
         socket
         |> cancel_countdown()
         |> assign(episode: nil, file: nil)
         |> play(extra, false)}

      {e, {:ok, extra}} ->
        {:noreply, push_patch(socket, to: here(show, e, extra), replace: true)}
    end
  end

  # The episode's version to play: the one asked for, the one playing when
  # it's the same episode, or the best.
  defp pick_file(socket, episode, id) do
    %{versions: versions, episode: current, file: file} = socket.assigns
    same = current && current.id == episode.id && file && file.id
    Catalog.pick_version(Map.get(versions, episode.id, []), id || same)
  end

  defp find_extra(_extras, nil), do: {:ok, nil}

  defp find_extra(extras, id),
    do: Enum.find_value(extras, :error, &(to_string(&1.id) == id && {:ok, &1}))

  # Loads the episode's file, or one of the show's extras, into the player.
  # The player loads the first itself; later ones are sent to it.
  defp play(socket, extra, autoplay) do
    %{episode: episode, file: file, progress: progress} = socket.assigns

    {playing, src, start, item} =
      case {extra, episode} do
        {nil, nil} ->
          {:nothing, nil, 0.0, nil}

        {nil, episode} ->
          {{:episode, episode.id, file && file.id}, stream_src(file),
           start_at(progress[episode.id]), "episode:#{episode.id}"}

        {extra, _} ->
          {{:extra, extra.id}, stream_src(extra), 0.0, nil}
      end

    previous = socket.assigns.playing

    socket =
      if connected?(socket) and previous != nil and previous != playing,
        do:
          push_event(socket, "player:load", %{
            src: src,
            start: start,
            item: item,
            poster: still(episode, socket.assigns.show),
            autoplay: autoplay or extra != nil,
            resume: same_episode?(previous, playing)
          }),
        else: socket

    assign(socket, extra: extra, playing: playing, src: src, start: start, item: item)
  end

  # Another version of the episode in the player.
  defp same_episode?({:episode, id, _}, {:episode, id, _}), do: true
  defp same_episode?(_previous, _playing), do: false

  defp find(seasons, s, e) do
    Enum.find_value(seasons, fn season ->
      Enum.find(season.episodes, fn {ep, _} ->
        ep.season_number == s and ep.episode_number == e
      end)
    end)
  end

  @impl true
  def handle_info(message, socket) when message in [:library_changed, :progress_changed],
    do: {:noreply, refresh(socket)}

  # Up next: a countdown, then the next episode plays.
  def handle_info(:countdown, %{assigns: %{countdown: %{seconds: 1, next: next}}} = socket) do
    socket = assign(socket, countdown: nil)
    {:noreply, push_patch(socket, to: episode_path(socket.assigns.show, next) <> "?autoplay=1")}
  end

  def handle_info(:countdown, %{assigns: %{countdown: %{} = countdown}} = socket) do
    {:noreply,
     assign(socket, countdown: %{countdown | seconds: countdown.seconds - 1, timer: tick()})}
  end

  def handle_info(:countdown, socket), do: {:noreply, socket}

  def handle_info({:subtitles_chosen, name}, socket),
    do: {:noreply, assign(socket, subtitle_showing: name, subtitling: false)}

  def handle_info({:subtitles_saved, file_name, name}, socket),
    do:
      {:noreply,
       socket
       |> assign(subtitle_showing: name, subtitling: false)
       |> put_flash(:info, "Saved #{file_name} next to the video.")}

  def handle_info({:fixed, show}, socket),
    do:
      {:noreply,
       socket
       |> put_flash(:info, "Now matched to #{show.name}.")
       |> push_navigate(to: ~p"/shows/#{show.id}")}

  @impl true
  def handle_event("watched", %{"episodes" => ids, "watched" => watched}, socket) do
    ids = ids |> String.split(",", trim: true) |> Enum.map(&String.to_integer/1)
    Progress.set_watched("episode", ids, watched == "true")
    {:noreply, load(socket)}
  end

  def handle_event("progress", params, socket) do
    case record(params) do
      {"episode", id, true} -> {:noreply, ended(socket, id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("play_next", _, %{assigns: %{countdown: %{next: next}}} = socket) do
    socket = cancel_countdown(socket)
    {:noreply, push_patch(socket, to: episode_path(socket.assigns.show, next) <> "?autoplay=1")}
  end

  def handle_event("cancel_next", _, socket), do: {:noreply, cancel_countdown(socket)}

  # The Edit popup: the show's type, fixing the match, refreshing, removing.
  def handle_event("edit", _, socket), do: {:noreply, assign(socket, :editing, :menu)}

  def handle_event("close_edit", _, socket),
    do: {:noreply, assign(socket, editing: nil, fixing: false)}

  def handle_event("fix", _, socket), do: {:noreply, assign(socket, editing: :fix, fixing: true)}

  def handle_event("set_kind", %{"kind" => kind}, socket) do
    case Catalog.set_show_kind(socket.assigns.show, kind) do
      {:ok, _} -> {:noreply, socket |> assign(:editing, nil) |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, inspect(message))}
    end
  end

  def handle_event("subtitles", _, socket), do: {:noreply, assign(socket, :subtitling, true)}

  def handle_event("versions", _, socket), do: {:noreply, assign(socket, :versioning, true)}

  def handle_event("close_versions", _, socket),
    do: {:noreply, assign(socket, :versioning, false)}

  def handle_event("version", %{"id" => id}, %{assigns: %{episode: %{} = episode}} = socket) do
    socket = assign(socket, :versioning, false)

    case Enum.find(Map.get(socket.assigns.versions, episode.id, []), &(to_string(&1.id) == id)) do
      nil ->
        {:noreply, socket}

      file ->
        {:noreply,
         push_patch(socket,
           to: episode_path(socket.assigns.show, episode) <> "?version=#{file.id}"
         )}
    end
  end

  def handle_event("version", _, socket), do: {:noreply, assign(socket, :versioning, false)}

  def handle_event("close_subtitles", _, socket),
    do: {:noreply, assign(socket, :subtitling, false)}

  # The player says which subtitles are on screen (also when they're
  # changed from its own menu).
  def handle_event("subtitles_showing", %{"label" => label}, socket),
    do: {:noreply, assign(socket, :subtitle_showing, label)}

  def handle_event("refresh", _, socket) do
    case Manage.refresh(socket.assigns.show) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:editing, nil)
         |> put_flash(:info, "Information refreshed from TMDB.")
         |> load()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("remove", _, socket) do
    show = socket.assigns.show
    socket = assign(socket, :leaving, true)
    Manage.remove_title(show)

    {:noreply,
     socket
     |> put_flash(:info, "#{show.name} is in the trash (Inbox/.trash).")
     |> push_navigate(to: ~p"/library/#{show.library.slug}")}
  end

  def handle_event("remove_file", %{"id" => id}, socket) do
    case Catalog.get_file(String.to_integer(id)) do
      %{show_id: show_id} = file when show_id == socket.assigns.show.id ->
        Manage.remove_file(file)

      _ ->
        :ok
    end

    {:noreply, refresh(socket)}
  end

  # Reloads the show, keeping the episode (and the version) in the player;
  # when that version is gone, the best one left plays.
  defp refresh(socket) do
    socket = load(socket)

    case socket.assigns[:episode] &&
           find(
             socket.assigns.seasons,
             socket.assigns.episode.season_number,
             socket.assigns.episode.episode_number
           ) do
      {episode, _best} ->
        file = pick_file(socket, episode, nil)
        file_id = file && file.id
        socket = assign(socket, episode: episode, file: file)

        case socket.assigns.playing do
          {:episode, _, id} when id != file_id -> play(socket, nil, false)
          _ -> socket
        end

      _ ->
        socket
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav}>
      <.player
        src={@src}
        poster={still(@episode, @show)}
        start={@start}
        item={@item}
      >
        <:overlay>
          <div :if={@countdown} class="next" role="status">
            <p class="label">Up next</p>
            <p>
              <span class="num">{code(@countdown.next.season_number, [@countdown.next.episode_number])}</span>
              {@countdown.next.name}
            </p>
            <p class="next__count" aria-live="polite">{@countdown.seconds}</p>
            <div class="actions" style="margin-top: var(--space-2)">
              <button type="button" class="button button--primary" phx-click="play_next">Play now</button>
              <button type="button" class="button" phx-click="cancel_next">Cancel</button>
            </div>
          </div>
        </:overlay>
      </.player>

      <section :if={@extra} class="now grid">
        <div class="span-6">
          <p class="now__code">{extra_label(@extra.extra_kind)}</p>
          <h1 class="head">{@extra.title}</h1>
          <p class="small muted">
            {[
              @extra.season_number &&
                season_title(
                  @show.kind,
                  @extra.season_number,
                  season_name(@seasons, @extra.season_number)
                ),
              seconds(@extra.duration)
            ]
            |> Enum.reject(&(&1 in [nil, false]))
            |> Enum.join(" · ")}
          </p>
        </div>
        <div class="from-7">
          <div class="actions">
            <.link :if={@episode} patch={episode_path(@show, @episode)} class="button">
              Back to {code(@episode.season_number, episode_numbers(@episode, @file))}
            </.link>
            <button type="button" class="button" phx-click="subtitles">Subtitles</button>
          </div>
        </div>
      </section>

      <section :if={@episode && !@extra} class="now grid">
        <div class="span-6">
          <p class="now__code">{code(@episode.season_number, episode_numbers(@episode, @file))}</p>
          <h1 class="head">{@episode.name}</h1>
          <p class="small muted">
            {[date(@episode.air_date), runtime(@episode.runtime)]
            |> Enum.reject(&is_nil/1)
            |> Enum.join(" · ")}
          </p>
          <.progress
            :if={Progress.in_progress?(@progress[@episode.id])}
            progress={@progress[@episode.id]}
          />
        </div>
        <div class="from-7">
          <p>{@episode.overview}</p>
          <div class="actions">
            <.watched_button ids={[@episode.id]} watched={finished?(@progress, @episode.id)} label="" />
            <button :if={@file} type="button" class="button" phx-click="subtitles">Subtitles</button>
            <button
              :if={length(Map.get(@versions, @episode.id, [])) > 1}
              type="button"
              class="button"
              phx-click="versions"
            >
              Versions
            </button>
            <button
              :if={@file}
              type="button"
              class="button"
              phx-click="remove_file"
              phx-value-id={@file.id}
              data-confirm={
                if length(Map.get(@versions, @episode.id, [])) > 1,
                  do: "Move this version (#{version(@file)}) to the trash? The others stay.",
                  else: "Move this episode's file to the trash?"
              }
            >
              {if length(Map.get(@versions, @episode.id, [])) > 1,
                do: "Remove version",
                else: "Remove episode"}
            </button>
          </div>
        </div>
      </section>

      <.subtitles_modal
        :if={@subtitling and (@extra || @file) != nil}
        file={@extra || @file}
        title={subtitles_title(@extra, @episode, @file)}
        showing={@subtitle_showing}
      />

      <.versions_modal
        :if={@versioning and !@extra and @file != nil}
        versions={Map.get(@versions, @episode.id, [])}
        current={@file}
        title={subtitles_title(nil, @episode, @file)}
      />

      <dl class="credits rule-2" style="margin-top: var(--space-4)">
        <div :if={@show.crew != []} class="credits__group">
          <dt>Created by</dt>
          <dd :for={person <- @show.crew}>{person["name"]}</dd>
        </div>
        <div :if={@show.cast != []} class="credits__group credits__group--wide">
          <dt>Starring</dt>
          <dd :for={person <- Enum.take(@show.cast, 8)}>{person["name"]}</dd>
        </div>
      </dl>

      <div class="masthead">
        <.link navigate={~p"/shows/#{@show.id}"} class="display">{@show.name}</.link>
        <span class="masthead__year">{short_year(@show.year)}</span>
      </div>

      <section class="grid about rule-2">
        <div class="about__text">
          <p :if={@show.tagline} class="tagline lead">{@show.tagline}</p>
          <p class="lead">{@show.overview}</p>
          <div class="actions">
            <.watched_button
              ids={all_ids(@seasons)}
              watched={all_finished?(@progress, all_ids(@seasons))}
              label=" show"
            />
            <button type="button" class="button" phx-click="edit">Edit</button>
          </div>
        </div>
        <dl class="about__specs cells">
          <.cell
            :if={@show.kind != ShowKind.default()}
            label="Type"
            value={ShowKind.label(@show.kind)}
          />
          <.cell label="First aired" value={date(@show.first_air_date)} />
          <.cell label="Status" value={@show.status} />
          <.cell label="Rated" value={@show.certification} />
          <.cell label="Genre" value={Enum.join(@show.genres, ", ")} />
          <.cell label="Seasons" value={@seasons |> Enum.count(&(&1.season.season_number > 0))} />
          <.cell label="Episodes" value={episode_count(@seasons)} />
          <.cell label="Video" value={@file && video(@file.probe)} />
          <.cell label="Audio" value={@file && audio(@file.probe)} />
        </dl>
      </section>

      <.modal :if={@editing == :menu} id="show-edit" title="Edit" on_close="close_edit">
        <:subtitle>{@show.name}</:subtitle>
        <div class="modal__body">
          <.modal_row label="Type">
            <div class="picks">
              <button
                :for={{value, label} <- ShowKind.all()}
                type="button"
                class="pick"
                phx-click="set_kind"
                phx-value-kind={value}
                disabled={value == @show.kind}
              >
                <span class="pick__name">{label}</span>
                <span class="small muted">{if value == @show.kind, do: "Current"}</span>
              </button>
            </div>
            <p class="field__hint">
              An anthology's seasons can each come from their own TMDB entry, and show their names.
            </p>
          </.modal_row>
          <.modal_row label="Match">
            <button type="button" class="button" phx-click="fix">Choose another title…</button>
          </.modal_row>
          <.modal_row label="Information">
            <button type="button" class="button" phx-click="refresh">Refresh from TMDB</button>
          </.modal_row>
          <.modal_row label="Remove">
            <button
              type="button"
              class="button"
              phx-click="remove"
              data-confirm={"Move #{@show.name} and all its files to the trash?"}
            >
              Move to the trash
            </button>
          </.modal_row>
        </div>
        <div class="modal__actions">
          <button type="button" class="link-button" phx-click="close_edit">Close</button>
        </div>
      </.modal>

      <.modal :if={@editing == :fix} id="show-fix" title="Fix match" on_close="close_edit">
        <:subtitle>
          Choose the right title. Its information replaces this one's, and the files are renamed to match.
        </:subtitle>
        <div class="modal__body">
          <.live_component module={CinemaWeb.FixMatchComponent} id="fix-match" title={@show} bare />
        </div>
        <div class="modal__actions">
          <button type="button" class="link-button" phx-click="close_edit">Cancel</button>
        </div>
      </.modal>

      <section
        :for={%{season: season, episodes: episodes} <- @seasons}
        class="season rule-3"
        id={"season-#{season.season_number}"}
      >
        <div class="section__head">
          <h2 class="head">{season_title(@show.kind, season.season_number, season.name)}</h2>
          <.watched_button
            ids={available_ids(episodes)}
            watched={all_finished?(@progress, available_ids(episodes))}
            label=" season"
            small
          />
        </div>

        <%= for {episode, file} <- episodes do %>
          <.link
            :if={file}
            patch={~p"/shows/#{@show.id}/s/#{episode.season_number}/e/#{episode.episode_number}"}
            class={["episode", current?(@episode, @extra, episode) && "episode--current"]}
            aria-current={current?(@episode, @extra, episode) && "true"}
          >
            <.episode_row
              episode={episode}
              progress={@progress[episode.id]}
              current={current?(@episode, @extra, episode)}
            />
          </.link>
          <div :if={!file} class="episode episode--missing">
            <.episode_row episode={episode} progress={nil} current={false} />
          </div>
        <% end %>
      </section>

      <section :if={@extras != []} class="section rule-3">
        <h2 class="head section__head">Extras</h2>
        <ul class="list">
          <li :for={extra <- @extras}>
            <span class="small muted">
              {extra_label(extra.extra_kind)}<span :if={extra.season_number}> · {season_title(
                @show.kind,
                extra.season_number,
                season_name(@seasons, extra.season_number)
              )}</span>
            </span>
            <.extra_link extra={extra} playing={@extra} to={here(@show, @episode, extra)} />
            <span class="small muted num">{seconds(extra.duration)}</span>
            <span class="end">
              <button
                type="button"
                class="link-button small"
                phx-click="remove_file"
                phx-value-id={extra.id}
                data-confirm={"Move #{extra.title} to the trash?"}
              >
                Remove
              </button>
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :episode, :map, required: true
  attr :progress, :any
  attr :current, :boolean

  defp episode_row(assigns) do
    ~H"""
    <.art
      path={@episode.still_path}
      size="w300"
      shape={:wide}
      progress={Progress.in_progress?(@progress) && @progress}
    />
    <p class="episode__code">
      E{pad(@episode.episode_number)}<span>S{pad(@episode.season_number)}</span>
    </p>
    <div>
      <p class="episode__title">{@episode.name}</p>
      <div class="episode__tags">
        <span :if={@current} class="tag">Selected</span>
        <span :if={@episode.runtime} class="tag tag--muted">{runtime(@episode.runtime)}</span>
        <span :if={match?(%{finished: true}, @progress)} class="tag tag--muted">Watched</span>
      </div>
    </div>
    <p class="episode__overview">{@episode.overview}</p>
    """
  end

  attr :ids, :list, required: true
  attr :watched, :boolean, required: true
  attr :label, :string, required: true
  attr :small, :boolean, default: false

  defp watched_button(assigns) do
    ~H"""
    <button
      :if={@ids != []}
      type="button"
      class={if @small, do: "link-button small", else: "button"}
      phx-click="watched"
      phx-value-episodes={Enum.join(@ids, ",")}
      phx-value-watched={to_string(!@watched)}
    >
      {if @watched, do: "Mark#{@label} unwatched", else: "Mark#{@label} watched"}
    </button>
    """
  end

  # The episode just ended: a file with several episodes counts for all of
  # them; then the next episode with its own file is up, after a countdown.
  defp ended(socket, id) do
    file = socket.assigns.file
    if file, do: Progress.set_watched("episode", Enum.map(file.episodes, & &1.id), true)

    case {next_after(socket.assigns.seasons, id, file), Cinema.Settings.get(:autoplay_seconds)} do
      {nil, _} -> socket
      {_next, 0} -> socket
      {next, seconds} -> assign(socket, countdown: %{next: next, seconds: seconds, timer: tick()})
    end
  end

  defp next_after(seasons, id, file) do
    ordered =
      seasons
      |> Enum.flat_map(& &1.episodes)
      |> Enum.filter(fn {_, f} -> f end)
      |> Enum.sort_by(fn {e, _} -> {e.season_number == 0, e.season_number, e.episode_number} end)

    ordered
    |> Enum.drop_while(fn {e, _} -> e.id != id end)
    |> Enum.drop(1)
    |> Enum.find_value(fn {e, f} -> if file == nil or f.id != file.id, do: e end)
  end

  defp tick, do: Process.send_after(self(), :countdown, 1000)

  defp cancel_countdown(%{assigns: %{countdown: %{timer: timer}}} = socket) do
    Process.cancel_timer(timer)
    assign(socket, countdown: nil)
  end

  defp cancel_countdown(socket), do: assign(socket, :countdown, nil)

  defp episode_path(show, e), do: ~p"/shows/#{show.id}/s/#{e.season_number}/e/#{e.episode_number}"

  # This page: the episode (or the show), playing an extra or not.
  defp here(show, episode, extra \\ nil)
  defp here(show, nil, nil), do: ~p"/shows/#{show.id}"
  defp here(show, nil, extra), do: ~p"/shows/#{show.id}?extra=#{extra.id}"
  defp here(show, e, nil), do: episode_path(show, e)
  defp here(show, e, extra), do: episode_path(show, e) <> "?extra=#{extra.id}"

  defp subtitles_title(nil, episode, file),
    do: "#{code(episode.season_number, episode_numbers(episode, file))} #{episode.name}"

  defp subtitles_title(extra, _episode, _file), do: extra.title

  defp still(nil, show), do: image(show.backdrop_path, "w1280")

  defp still(episode, show),
    do: image(episode.still_path, "original") || image(show.backdrop_path, "w1280")

  defp episode_numbers(episode, %{episodes: [_ | _] = eps}),
    do:
      eps
      |> Enum.map(& &1.episode_number)
      |> Enum.sort()
      |> then(&if(episode.episode_number in &1, do: &1, else: [episode.episode_number]))

  defp episode_numbers(episode, _), do: [episode.episode_number]

  defp current?(nil, _extra, _episode), do: false
  defp current?(selected, nil, episode), do: selected.id == episode.id
  defp current?(_selected, _extra, _episode), do: false

  defp season_name(seasons, n),
    do: Enum.find_value(seasons, fn %{season: s} -> s.season_number == n && s.name end)

  defp available_ids(episodes), do: for({e, file} <- episodes, file, do: e.id)
  defp all_ids(seasons), do: Enum.flat_map(seasons, &available_ids(&1.episodes))

  defp finished?(progress, id), do: match?(%{finished: true}, progress[id])
  defp all_finished?(_progress, []), do: false
  defp all_finished?(progress, ids), do: Enum.all?(ids, &finished?(progress, &1))

  defp episode_count(seasons) do
    total = seasons |> Enum.flat_map(& &1.episodes) |> length()
    have = seasons |> Enum.flat_map(&available_ids(&1.episodes)) |> length()
    if have == total, do: "#{total}", else: "#{have} of #{total}"
  end
end
