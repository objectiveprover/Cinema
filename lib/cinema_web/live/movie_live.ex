defmodule CinemaWeb.MovieLive do
  @moduledoc """
  A movie: the player on a black band, then the movie set like a poster:
  the title large with its year, runtime and rating, what it's about, its
  details, the credits with the cast, extras and files. `?version=<id>`
  plays one of its versions (the best one otherwise, or the one picked
  before); `?extra=<id>` plays one of its extras instead (without
  recording progress).
  """
  use CinemaWeb, :live_view

  alias Cinema.{Catalog, Progress}
  alias Cinema.Catalog.Manage

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    movie =
      case Integer.parse(id) do
        {id, ""} -> Catalog.get_movie(id)
        _ -> nil
      end

    case movie do
      %{} ->
        if connected?(socket) do
          Phoenix.PubSub.subscribe(Cinema.PubSub, "library")
          Phoenix.PubSub.subscribe(Cinema.PubSub, "progress")
        end

        {:ok,
         socket
         |> assign(
           movie: movie,
           page_title: movie.title,
           fixing: false,
           subtitling: false,
           subtitle_showing: nil,
           file: nil,
           part: nil,
           extra: nil,
           playing: nil
         )
         |> load()}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That movie isn't in the library.")
         |> push_navigate(to: ~p"/")}
    end
  end

  defp load(socket) do
    case Catalog.get_movie(socket.assigns.movie.id) do
      # Gone: removed or re-matched here (this page is already moving on),
      # or elsewhere (back to the library).
      nil ->
        if socket.assigns[:leaving] == true or socket.assigns.fixing,
          do: socket,
          else: push_navigate(socket, to: ~p"/library/#{socket.assigns.movie.library.slug}")

      movie ->
        files = Catalog.movie_files(movie)

        socket
        |> assign(
          movie: movie,
          files: files,
          file:
            Catalog.pick_version(files.versions, socket.assigns.file && socket.assigns.file.id),
          progress: Progress.get("movie", movie.id)
        )
        |> leave_missing_extra()
        |> follow_version()
    end
  end

  # The version in the player was removed: the best one left plays instead.
  defp follow_version(%{assigns: %{playing: {:movie, id, _}, file: file}} = socket)
       when id != nil and (file == nil or file.id != id),
       do: play(socket, nil)

  defp follow_version(socket), do: socket

  # The extra being played was removed: back to the movie.
  defp leave_missing_extra(%{assigns: %{extra: %{id: id}, files: files, movie: movie}} = socket) do
    if Enum.any?(files.extras, &(&1.id == id)),
      do: socket,
      else: push_patch(socket, to: ~p"/movies/#{movie.id}", replace: true)
  end

  defp leave_missing_extra(socket), do: socket

  @impl true
  def handle_params(params, _url, socket) do
    %{movie: movie, files: files} = socket.assigns
    extra = params["extra"] && Enum.find(files.extras, &(to_string(&1.id) == params["extra"]))

    if params["extra"] && !extra do
      {:noreply, push_patch(socket, to: ~p"/movies/#{movie.id}", replace: true)}
    else
      # Without `?version`, the version picked before stays.
      selected = params["version"] || (socket.assigns.file && socket.assigns.file.id)
      file = Catalog.pick_version(files.versions, selected)
      {:noreply, socket |> assign(file: file) |> play(extra)}
    end
  end

  # Loads the movie (the version picked) or one of its extras into the
  # player. The player loads the first itself; later ones are sent to it.
  # Another version of the movie goes on from where the player is. A movie
  # in several parts starts at the part where it was left, or at `part`
  # (an index).
  defp play(socket, extra, autoplay \\ false, part \\ nil) do
    {playing, src, start, item, part} =
      case extra do
        nil ->
          file = socket.assigns.file

          part =
            cond do
              file == nil -> nil
              part == nil -> part_at(file, start_at(socket.assigns.progress))
              true -> part_info(file, part, 0.0)
            end

          {{:movie, file && file.id, part && part.index}, stream_src(part && part.file),
           (part && part.start) || 0.0, "movie:#{socket.assigns.movie.id}", part}

        extra ->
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
              poster: image(socket.assigns.movie.backdrop_path, "w1280"),
              autoplay: autoplay or extra != nil,
              resume: other_version?(previous, playing)
            })
          ),
        else: socket

    assign(socket, extra: extra, playing: playing, src: src, start: start, item: item, part: part)
  end

  # Another version of the movie in the player (not its next part).
  defp other_version?({:movie, a, _}, {:movie, b, _}), do: a != b
  defp other_version?(_previous, _playing), do: false

  @impl true
  def handle_info(message, socket) when message in [:library_changed, :progress_changed],
    do: {:noreply, load(socket)}

  def handle_info({:subtitles_chosen, name}, socket),
    do: {:noreply, assign(socket, subtitle_showing: name, subtitling: false)}

  def handle_info({:subtitles_saved, file_name, name}, socket),
    do:
      {:noreply,
       socket
       |> assign(subtitle_showing: name, subtitling: false)
       |> put_flash(:info, "Saved #{file_name} next to the video.")}

  def handle_info({:fixed, movie}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Now matched to #{movie.title}.")
     |> push_navigate(to: ~p"/movies/#{movie.id}")}
  end

  @impl true
  def handle_event("watched", %{"watched" => value}, socket) do
    Progress.set_watched("movie", [socket.assigns.movie.id], value == "true")
    {:noreply, load(socket)}
  end

  def handle_event("progress", params, socket) do
    record(params)
    {:noreply, socket}
  end

  # A part of the movie ended: the next one plays.
  def handle_event("part_ended", _, %{assigns: %{part: %{last: false, index: i}}} = socket),
    do: {:noreply, play(socket, nil, true, i + 1)}

  def handle_event("part_ended", _, socket), do: {:noreply, socket}

  def handle_event("fix", _, socket), do: {:noreply, update(socket, :fixing, &(!&1))}
  def handle_event("subtitles", _, socket), do: {:noreply, assign(socket, :subtitling, true)}

  def handle_event("close_subtitles", _, socket),
    do: {:noreply, assign(socket, :subtitling, false)}

  def handle_event("version", %{"file_id" => id}, socket) do
    movie = socket.assigns.movie

    case Enum.find(socket.assigns.files.versions, &(to_string(&1.id) == id)) do
      nil -> {:noreply, socket}
      file -> {:noreply, push_patch(socket, to: ~p"/movies/#{movie.id}?version=#{file.id}")}
    end
  end

  # The player says which subtitles are on screen (also when they're
  # changed from its own menu).
  def handle_event("subtitles_showing", %{"label" => label}, socket),
    do: {:noreply, assign(socket, :subtitle_showing, label)}

  def handle_event("refresh", _, socket) do
    case Manage.refresh(socket.assigns.movie) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Information refreshed from TMDB.") |> load()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("remove", _, socket) do
    movie = socket.assigns.movie
    socket = assign(socket, :leaving, true)
    Manage.remove_title(movie)

    {:noreply,
     socket
     |> put_flash(:info, "#{movie.title} is in the trash (Inbox/.trash).")
     |> push_navigate(to: ~p"/library/#{movie.library.slug}")}
  end

  def handle_event("remove_file", %{"id" => id}, socket) do
    file =
      Enum.find(
        socket.assigns.files.versions ++ socket.assigns.files.extras,
        &(to_string(&1.id) == id)
      )

    if file, do: Manage.remove_file(file)
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav}>
      <.player
        src={@src}
        poster={image(@movie.backdrop_path, "w1280")}
        start={@start}
        item={@item}
        part={@part}
      />

      <div class="masthead">
        <h1 class="display">{@movie.title}</h1>
        <p class="masthead__end">
          <span :if={@movie.year} class="masthead__year">{@movie.year}</span>
          <span :if={@movie.runtime}>{runtime(@movie.runtime)}</span>
          <span :if={@movie.certification not in [nil, ""]}>{@movie.certification}</span>
          <span :if={!@extra and part_label(@part)}>{part_label(@part)}</span>
        </p>
      </div>

      <section :if={@extra} class="now split">
        <div class="pane">
          <p class="label now__code">{extra_label(@extra.extra_kind)}</p>
          <h2>{@extra.title}</h2>
          <p class="small muted">{seconds(@extra.duration)}</p>
        </div>
        <div class="pane">
          <div class="actions">
            <.link patch={~p"/movies/#{@movie.id}"} class="button">Back to the movie</.link>
            <button type="button" class="button" phx-click="subtitles">Subtitles</button>
          </div>
        </div>
      </section>

      <section class="about split">
        <div class="pane about__text">
          <p :if={@movie.tagline} class="tagline lead">{@movie.tagline}</p>
          <p class="lead">{@movie.overview}</p>
          <.progress :if={Progress.in_progress?(@progress)} progress={@progress} />
          <div class="actions">
            <button
              :if={!watched?(@progress)}
              type="button"
              class="button"
              phx-click="watched"
              phx-value-watched="true"
            >Mark watched</button>
            <button
              :if={watched?(@progress)}
              type="button"
              class="button"
              phx-click="watched"
              phx-value-watched="false"
            >Mark unwatched</button>
            <button
              :if={!@extra and @files.versions != []}
              type="button"
              class="button"
              phx-click="subtitles"
            >
              Subtitles
            </button>
            <.version_select
              :if={!@extra and @file != nil and length(@files.versions) > 1}
              versions={@files.versions}
              current={@file}
            />
          </div>
          <div class="actions actions--quiet">
            <button type="button" class="link-button" phx-click="fix">Fix match</button>
            <button type="button" class="link-button" phx-click="refresh">
              Refresh information
            </button>
            <button
              type="button"
              class="link-button"
              phx-click="remove"
              data-confirm={"Move #{@movie.title} and all its files to the trash?"}
            >
              Remove
            </button>
          </div>
        </div>
        <dl class="pane about__specs cells">
          <.cell
            label="Score"
            value={
              @movie.vote_average && @movie.vote_average > 0 &&
                :erlang.float_to_binary(@movie.vote_average * 1.0, decimals: 1)
            }
          />
          <.cell label="Released" value={date(@movie.release_date)} />
          <.cell label="Genre" value={Enum.join(@movie.genres, ", ")} />
          <.cell label="Video" value={@file && video(@file.probe)} />
          <.cell label="Audio" value={@file && audio(@file.probe)} />
          <.cell label="Subtitles" value={@file && subtitles(@file)} />
          <.cell label="Watched" value={watched_label(@progress)} />
        </dl>
      </section>

      <.subtitles_modal
        :if={@subtitling and (@extra || @file) != nil}
        file={@extra || (@part && @part.file) || @file}
        title={if @extra, do: @extra.title, else: @movie.title}
        showing={@subtitle_showing}
      />

      <.live_component
        :if={@fixing}
        module={CinemaWeb.FixMatchComponent}
        id="fix-match"
        title={@movie}
      />

      <section
        :if={credits(@movie) != [] or @movie.cast != []}
        class="section"
        aria-labelledby="credits"
      >
        <h2 id="credits" class="section__head">Credits</h2>
        <dl class="credits">
          <.credit :for={{label, people} <- credits(@movie)} label={label} people={people} />
          <.cast :if={@movie.cast != []} people={@movie.cast} />
        </dl>
      </section>

      <section :if={@files.extras != []} class="section">
        <h2 class="section__head">Extras</h2>
        <ul class="list">
          <li :for={extra <- @files.extras}>
            <span class="small muted">{extra_label(extra.extra_kind)}</span>
            <.extra_link
              extra={extra}
              playing={@extra}
              to={~p"/movies/#{@movie.id}?extra=#{extra.id}"}
            />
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

      <section class="section">
        <h2 class="section__head">Files</h2>
        <ul class="list">
          <li :for={file <- @files.versions}>
            <span class="small muted">{file.edition || file.version_label}</span>
            <span class="small">
              <.version_link
                file={file}
                playing={!@extra and @file != nil and @file.id == file.id}
                tag={length(@files.versions) > 1}
                to={~p"/movies/#{@movie.id}?version=#{file.id}"}
              /><br />
              <span class="muted">
                Imported as {Enum.map_join(Catalog.version_parts(file), ", ", & &1.original_name)}
              </span>
            </span>
            <span class="small muted num">
              {Catalog.version_parts(file) |> Enum.map(&(&1.size || 0)) |> Enum.sum() |> size()}
            </span>
            <span class="end">
              <button
                :if={length(@files.versions) > 1}
                type="button"
                class="link-button small"
                phx-click="remove_file"
                phx-value-id={file.id}
                data-confirm="Move this version to the trash?"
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

  @doc "An extra's title, which plays it; the one playing says so."
  attr :extra, :map, required: true
  attr :playing, :map, default: nil
  attr :to, :string, required: true

  def extra_link(assigns) do
    ~H"""
    <span :if={@playing && @playing.id == @extra.id}>
      <strong>{@extra.title}</strong> <span class="tag tag--here">Playing</span>
    </span>
    <.link :if={!(@playing && @playing.id == @extra.id)} patch={@to}>{@extra.title}</.link>
    """
  end

  # A version's path, which plays it; the one in the player isn't a link,
  # and says so when there are others to tell it from.
  attr :file, :map, required: true
  attr :playing, :boolean, required: true
  attr :tag, :boolean, required: true
  attr :to, :string, required: true

  defp version_link(assigns) do
    ~H"""
    <span :if={@playing} class="video__path">{@file.path}</span>
    <span :if={@playing and @tag} class="tag tag--here">Playing</span>
    <.link :if={!@playing} patch={@to} class="video__path">{@file.path}</.link>
    """
  end

  @doc "A job in the credits: its label over the people who did it."
  attr :label, :string, required: true
  attr :people, :list, required: true

  def credit(assigns) do
    ~H"""
    <div :if={@people != []} class="credits__group">
      <dt>{@label}</dt>
      <dd :for={person <- @people}>{person["name"]}</dd>
    </div>
    """
  end

  @doc "The cast in the credits: each name with the character under it."
  attr :people, :list, required: true

  def cast(assigns) do
    ~H"""
    <div class="credits__group credits__group--cast">
      <dt>Cast</dt>
      <dd :for={person <- @people}>
        {person["name"]}
        <span :if={person["character"] not in [nil, ""]} class="small muted">
          {person["character"]}
        </span>
      </dd>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true

  def cell(assigns) do
    ~H"""
    <div :if={@value not in [nil, "", false]} class="cell">
      <dt>{@label}</dt>
      <dd>{@value}</dd>
    </div>
    """
  end

  # The jobs the credits name, each with the people who did it; jobs no one
  # is listed for are left out.
  defp credits(movie) do
    [
      {"Directed by", ["Director"]},
      {"Written by", ~w(Screenplay Writer Story Novel Characters)},
      {"Music by", ["Original Music Composer"]}
    ]
    |> Enum.map(fn {label, jobs} -> {label, crew(movie, jobs)} end)
    |> Enum.reject(fn {_label, people} -> people == [] end)
  end

  defp crew(movie, jobs),
    do: movie.crew |> Enum.filter(&(&1["job"] in jobs)) |> Enum.uniq_by(& &1["name"])

  defp watched?(progress), do: match?(%{finished: true}, progress)

  defp watched_label(%{finished: true}), do: "Yes"

  defp watched_label(progress),
    do: if(Progress.in_progress?(progress), do: "#{round(Progress.fraction(progress) * 100)}%")

  def extra_label("featurette"), do: "Featurette"
  def extra_label("behind_the_scenes"), do: "Behind the scenes"
  def extra_label("deleted"), do: "Deleted scene"
  def extra_label("interview"), do: "Interview"
  def extra_label("scene"), do: "Scene"
  def extra_label("short"), do: "Short"
  def extra_label("trailer"), do: "Trailer"
  def extra_label("sample"), do: "Sample"
  def extra_label(_), do: "Extra"
end
