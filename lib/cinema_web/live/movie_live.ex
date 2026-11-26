defmodule CinemaWeb.MovieLive do
  @moduledoc """
  A movie: the player on a black band, then the movie set like a poster:
  credits, the title large with its year, what it's about, its details, the
  cast, extras and files.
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

        socket =
          socket
          |> assign(movie: movie, page_title: movie.title, fixing: false, subtitling: false)
          |> load()

        best = List.first(socket.assigns.files.versions)
        {:ok, assign(socket, src: stream_src(best), start: start_at(socket.assigns.progress))}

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
        assign(socket, movie: movie, files: files, progress: Progress.get("movie", movie.id))
    end
  end

  @impl true
  def handle_info(message, socket) when message in [:library_changed, :progress_changed],
    do: {:noreply, load(socket)}

  def handle_info({:subtitles_saved, name}, socket),
    do:
      {:noreply,
       put_flash(socket, :info, "Saved #{name}. It's offered the next time the movie starts.")}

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

  def handle_event("fix", _, socket), do: {:noreply, update(socket, :fixing, &(!&1))}
  def handle_event("subtitles", _, socket), do: {:noreply, update(socket, :subtitling, &(!&1))}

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
        item={"movie:#{@movie.id}"}
      />

      <dl class="credits">
        <.credit label="Directed by" people={crew(@movie, ["Director"])} />
        <.credit
          label="Written by"
          people={crew(@movie, ~w(Screenplay Writer Story Novel Characters))}
        />
        <.credit label="Music by" people={crew(@movie, ["Original Music Composer"])} />
        <div :if={@movie.cast != []} class="credits__group credits__group--wide">
          <dt>Starring</dt>
          <dd :for={person <- Enum.take(@movie.cast, 8)}>{person["name"]}</dd>
        </div>
      </dl>

      <div class="masthead">
        <h1 class="display">{@movie.title}</h1>
        <span class="masthead__year">{short_year(@movie.year)}</span>
      </div>

      <section class="grid about rule-2">
        <div class="about__text">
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
            <button :if={@files.versions != []} type="button" class="button" phx-click="subtitles">
              Find subtitles
            </button>
            <button type="button" class="button" phx-click="fix">Fix match</button>
            <button type="button" class="button" phx-click="refresh">Refresh information</button>
            <button
              type="button"
              class="button"
              phx-click="remove"
              data-confirm={"Move #{@movie.title} and all its files to the trash?"}
            >
              Remove
            </button>
          </div>
        </div>
        <dl class="about__specs cells">
          <.cell label="Year" value={@movie.year} />
          <.cell label="Runtime" value={runtime(@movie.runtime)} />
          <.cell label="Rated" value={@movie.certification} />
          <.cell
            label="Score"
            value={
              @movie.vote_average && @movie.vote_average > 0 &&
                :erlang.float_to_binary(@movie.vote_average * 1.0, decimals: 1)
            }
          />
          <.cell label="Released" value={date(@movie.release_date)} />
          <.cell label="Genre" value={Enum.join(@movie.genres, ", ")} />
          <.cell label="Video" value={main(@files) && video(main(@files).probe)} />
          <.cell label="Audio" value={main(@files) && audio(main(@files).probe)} />
          <.cell label="Subtitles" value={main(@files) && subtitles(main(@files))} />
          <.cell label="Watched" value={watched_label(@progress)} />
        </dl>
      </section>

      <.live_component
        :if={@subtitling and @files.versions != []}
        module={CinemaWeb.SubtitlesComponent}
        id="subtitles"
        file={hd(@files.versions)}
      />

      <.live_component
        :if={@fixing}
        module={CinemaWeb.FixMatchComponent}
        id="fix-match"
        title={@movie}
      />

      <section :if={@movie.cast != []} class="section rule-3">
        <h2 class="head section__head">Cast</h2>
        <ul class="cast">
          <li :for={person <- @movie.cast}>
            <p class="cast__name">{person["name"]}</p>
            <p class="small muted">{person["character"]}</p>
          </li>
        </ul>
      </section>

      <section :if={@files.extras != []} class="section rule-3">
        <h2 class="head section__head">Extras</h2>
        <ul class="list">
          <li :for={extra <- @files.extras}>
            <span class="small muted">{extra_label(extra.extra_kind)}</span>
            <span>{extra.title}</span>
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

      <section class="section rule-4">
        <h2 class="label section__head">Files</h2>
        <ul class="list">
          <li :for={file <- @files.versions}>
            <span class="small muted">{file.version_label}</span>
            <span class="small">
              <span class="video__path">{file.path}</span><br />
              <span class="muted">Imported as {file.original_name}</span>
            </span>
            <span class="small muted num">{size(file.size)}</span>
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

  attr :label, :string, required: true
  attr :people, :list, required: true

  defp credit(assigns) do
    ~H"""
    <div :if={@people != []} class="credits__group">
      <dt>{@label}</dt>
      <dd :for={person <- @people}>{person["name"]}</dd>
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

  defp crew(movie, jobs),
    do: movie.crew |> Enum.filter(&(&1["job"] in jobs)) |> Enum.uniq_by(& &1["name"])

  defp main(%{versions: [file | _]}), do: file
  defp main(_), do: nil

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
