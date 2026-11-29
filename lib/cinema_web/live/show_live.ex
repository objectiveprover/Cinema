defmodule CinemaWeb.ShowLive do
  @moduledoc """
  A show, opened on an episode: the player on a black band, the episode,
  the show, and every episode of every season (those without a file
  greyed out). `/shows/:id` opens the episode to watch next. An episode
  with several versions plays the best, or the one picked with
  `?version=<id>`; one split over several files plays its parts one after
  another. `?extra=<id>` plays one of the show's extras instead (without
  recording progress).
  """
  use CinemaWeb, :live_view

  alias Cinema.{Catalog, Progress}
  alias Cinema.Catalog.{Manage, ShowKind}
  import CinemaWeb.MovieLive, only: [cast: 1, cell: 1, credit: 1, extra_label: 1, extra_link: 1]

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
               episode: nil,
               file: nil,
               part: nil,
               extra: nil,
               playing: nil,
               matching: nil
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
  # The player loads the first itself; later ones are sent to it. An
  # episode in several parts starts at the part where it was left, or at
  # `part` (an index).
  defp play(socket, extra, autoplay, part \\ nil) do
    %{episode: episode, file: file, progress: progress} = socket.assigns

    {playing, src, start, item, part} =
      case {extra, episode} do
        {nil, nil} ->
          {:nothing, nil, 0.0, nil, nil}

        {nil, episode} ->
          part =
            cond do
              file == nil -> nil
              part == nil -> part_at(file, start_at(progress[episode.id]))
              true -> part_info(file, part, 0.0)
            end

          {{:episode, episode.id, file && file.id, part && part.index},
           stream_src(part && part.file), (part && part.start) || 0.0, "episode:#{episode.id}",
           part}

        {extra, _} ->
          {{:extra, extra.id}, stream_src(extra), 0.0, nil, nil}
      end

    previous = socket.assigns.playing

    socket =
      if connected?(socket) and previous != nil and previous != playing,
        do:
          push_event(
            socket,
            "player:load",
            Map.merge(part_event(part), %{
              src: src,
              start: start,
              item: item,
              poster: still(episode, socket.assigns.show),
              autoplay: autoplay or extra != nil,
              resume: other_version?(previous, playing)
            })
          ),
        else: socket

    assign(socket, extra: extra, playing: playing, src: src, start: start, item: item, part: part)
  end

  # Another version of the episode in the player (not its next part).
  defp other_version?({:episode, id, a, _}, {:episode, id, b, _}), do: a != b
  defp other_version?(_previous, _playing), do: false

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

  # A part of the episode ended: the next one plays.
  def handle_event("part_ended", _, %{assigns: %{part: %{last: false, index: i}}} = socket),
    do: {:noreply, play(socket, nil, true, i + 1)}

  def handle_event("part_ended", _, socket), do: {:noreply, socket}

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
      {:ok, _} -> {:noreply, load(socket)}
      {:error, message} -> {:noreply, put_flash(socket, :error, inspect(message))}
    end
  end

  def handle_event("subtitles", _, socket), do: {:noreply, assign(socket, :subtitling, true)}

  def handle_event("version", %{"file_id" => id}, %{assigns: %{episode: %{} = episode}} = socket) do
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

  def handle_event("version", _, socket), do: {:noreply, socket}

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

  # An extra's Edit popup: matching it with an episode that has no video
  # (often a special that was filed as an extra).
  def handle_event("edit_extra", %{"id" => id}, socket),
    do:
      {:noreply,
       assign(socket, :matching, Enum.find(socket.assigns.extras, &(to_string(&1.id) == id)))}

  def handle_event("close_extra_edit", _, socket), do: {:noreply, assign(socket, :matching, nil)}

  def handle_event(
        "match_extra",
        %{"episode" => id},
        %{assigns: %{matching: %{} = extra}} = socket
      ) do
    episode =
      socket.assigns.seasons
      |> missing_episodes()
      |> Enum.flat_map(&elem(&1, 1))
      |> Enum.find(&(to_string(&1.id) == id))

    case episode && Manage.extra_to_episode(extra, episode) do
      {:ok, _file} ->
        {:noreply,
         socket
         |> assign(:matching, nil)
         |> put_flash(
           :info,
           "#{extra.title} is now #{code(episode.season_number, [episode.episode_number])}" <>
             if(episode.name, do: " · #{episode.name}.", else: ".")
         )
         |> refresh()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}

      nil ->
        {:noreply, put_flash(socket, :error, "That episode already has a video.")}
    end
  end

  def handle_event("match_extra", _, socket), do: {:noreply, socket}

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
          {:episode, _, id, _} when id != file_id -> play(socket, nil, false)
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
        part={@part}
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

      <.subtitles_modal
        :if={@subtitling and (@extra || @file) != nil}
        file={@extra || (@part && @part.file) || @file}
        title={subtitles_title(@extra, @episode, @file)}
        showing={@subtitle_showing}
      />

      <div class="masthead">
        <h1 class="display"><.link navigate={~p"/shows/#{@show.id}"}>{@show.name}</.link></h1>
        <p class="masthead__end">
          <span :if={@show.year} class="masthead__year">{@show.year}</span>
          <span :if={@show.certification not in [nil, ""]}>{@show.certification}</span>
        </p>
      </div>

      <section :if={@extra} class="now split">
        <div class="pane">
          <p class="label now__code">{extra_label(@extra.extra_kind)}</p>
          <h2>{@extra.title}</h2>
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
        <div class="pane">
          <div class="actions">
            <.link :if={@episode} patch={episode_path(@show, @episode)} class="button">
              Back to {code(@episode.season_number, episode_numbers(@episode, @file))}
            </.link>
            <button type="button" class="button" phx-click="subtitles">Subtitles</button>
          </div>
        </div>
      </section>

      <section :if={@episode && !@extra} class="now split">
        <div class="pane">
          <p class="label now__code">
            {code(@episode.season_number, episode_numbers(@episode, @file))}
            <span :if={part_label(@part)} class="muted">· {part_label(@part)}</span>
          </p>
          <h2>{@episode.name}</h2>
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
        <div class="pane">
          <p>{@episode.overview}</p>
          <div class="actions">
            <.watched_button ids={[@episode.id]} watched={finished?(@progress, @episode.id)} label="" />
            <button :if={@file} type="button" class="button" phx-click="subtitles">Subtitles</button>
            <.version_select
              :if={@file != nil and length(Map.get(@versions, @episode.id, [])) > 1}
              versions={Map.get(@versions, @episode.id, [])}
              current={@file}
            />
          </div>
          <div :if={@file} class="actions actions--quiet">
            <button
              type="button"
              class="link-button"
              phx-click="remove_file"
              phx-value-id={@file.id}
              data-confirm={
                cond do
                  length(Map.get(@versions, @episode.id, [])) > 1 ->
                    "Move this version (#{version(@file)}) to the trash? The others stay."

                  length(@file.parts) > 1 ->
                    "Move this episode's #{length(@file.parts)} files to the trash?"

                  true ->
                    "Move this episode's file to the trash?"
                end
              }
            >
              {if length(Map.get(@versions, @episode.id, [])) > 1,
                do: "Remove version",
                else: "Remove episode"}
            </button>
          </div>
        </div>
      </section>

      <section class="about split">
        <div class="pane about__text">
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
        <dl class="pane about__specs cells">
          <.cell
            :if={@show.kind != ShowKind.default()}
            label="Type"
            value={ShowKind.label(@show.kind)}
          />
          <.cell label="First aired" value={date(@show.first_air_date)} />
          <.cell label="Status" value={@show.status} />
          <.cell label="Genre" value={Enum.join(@show.genres, ", ")} />
          <.cell label="Seasons" value={@seasons |> Enum.count(&(&1.season.season_number > 0))} />
          <.cell label="Episodes" value={episode_count(@seasons)} />
          <.cell label="Video" value={@file && video(@file.probe)} />
          <.cell label="Audio" value={@file && audio(@file.probe)} />
        </dl>
      </section>

      <section
        :if={@show.crew != [] or @show.cast != []}
        class="section"
        aria-labelledby="credits"
      >
        <h2 id="credits" class="section__head">Credits</h2>
        <dl class="credits">
          <.credit label="Created by" people={@show.crew} />
          <.cast :if={@show.cast != []} people={Enum.take(@show.cast, 12)} />
        </dl>
      </section>

      <.modal :if={@editing == :menu} id="show-edit" title="Edit" on_close="close_edit">
        <:subtitle>{@show.name}</:subtitle>
        <div class="modal__body">
          <.modal_row label="Type">
            <form id="show-kind-form" phx-change="set_kind">
              <select class="select select--inline" name="kind" aria-label="Type">
                <option
                  :for={{value, label} <- ShowKind.all()}
                  value={value}
                  selected={value == @show.kind}
                >
                  {label}
                </option>
              </select>
            </form>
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
        class="season"
        id={"season-#{season.season_number}"}
      >
        <div class="section__head">
          <h2>{season_title(@show.kind, season.season_number, season.name)}</h2>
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
            <.episode_row episode={episode} progress={nil} current={false} missing />
          </div>
        <% end %>
      </section>

      <section :if={@extras != []} class="section">
        <h2 class="section__head">Extras</h2>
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
                phx-click="edit_extra"
                phx-value-id={extra.id}
              >
                Edit
              </button>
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

      <.modal :if={@matching} id="extra-edit" title="Edit" on_close="close_extra_edit">
        <:subtitle>{extra_label(@matching.extra_kind)} · {@matching.title}</:subtitle>
        <form id="extra-match-form" class="modal__body" phx-submit="match_extra">
          <p class="label">Match with a missing episode</p>
          <p class="field__hint">
            The video becomes that episode: it moves to the episode's season, named after it,
            with its subtitles.
          </p>
          <p :if={missing_episodes(@seasons) == []} class="muted">
            Every episode of {@show.name} already has a video.
          </p>
          <div :for={{season, episodes} <- missing_episodes(@seasons)} class="choices">
            <h3 class="choices__head">
              {season_title(@show.kind, season.season_number, season.name)}
            </h3>
            <label :for={episode <- episodes} class="choice choice--missing">
              <input type="radio" name="episode" value={episode.id} required />
              <span class="choice__name">
                <span class="num">{code(episode.season_number, [episode.episode_number])}</span>
                {episode.name}
              </span>
              <span class="small muted">{date(episode.air_date)}</span>
            </label>
          </div>
          <div class="modal__actions">
            <button :if={missing_episodes(@seasons) != []} class="button button--primary">
              Match
            </button>
            <button type="button" class="link-button" phx-click="close_extra_edit">Cancel</button>
          </div>
        </form>
      </.modal>
    </Layouts.app>
    """
  end

  # Episodes without a video, by season: Specials first (where a video filed
  # as an extra usually belongs), then the seasons in order.
  defp missing_episodes(seasons) do
    seasons
    |> Enum.map(fn %{season: season, episodes: episodes} ->
      {season, for({episode, nil} <- episodes, do: episode)}
    end)
    |> Enum.reject(fn {_season, episodes} -> episodes == [] end)
    |> Enum.sort_by(fn {season, _} -> season.season_number != 0 end)
  end

  attr :episode, :map, required: true
  attr :progress, :any
  attr :current, :boolean
  attr :missing, :boolean, default: false, doc: "no file of it is in the library"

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
      <h3 class="episode__title">{@episode.name}</h3>
      <div class="episode__tags">
        <span :if={@current} class="tag tag--here">Selected</span>
        <span :if={@missing} class="tag">Not in library</span>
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
