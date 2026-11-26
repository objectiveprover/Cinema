defmodule CinemaWeb.MediaComponents do
  @moduledoc "Posters, stills and progress bars."
  use Phoenix.Component

  alias Cinema.Progress
  import CinemaWeb.Format, only: [image: 2]

  @doc "A poster (2:3) or a still/backdrop (16:9), blank until the image arrives."
  attr :path, :string, default: nil
  attr :size, :string, required: true
  attr :shape, :atom, values: [:poster, :wide], default: :poster
  attr :progress, :any, default: nil
  attr :class, :string, default: nil

  def art(assigns) do
    ~H"""
    <div class={["art", "art--#{@shape}", @class]}>
      <img :if={@path} src={image(@path, @size)} alt="" loading="lazy" />
      <.progress :if={@progress} progress={@progress} />
    </div>
    """
  end

  @doc "How much of a title has been watched, as a 2px bar."
  attr :progress, :any, required: true

  def progress(assigns) do
    ~H"""
    <div
      class="progress"
      role="progressbar"
      aria-valuenow={round(Progress.fraction(@progress) * 100)}
      aria-valuemin="0"
      aria-valuemax="100"
    >
      <span style={"width: #{Float.round(Progress.fraction(@progress) * 100, 1)}%"}></span>
    </div>
    """
  end

  @doc "A title's poster with its name and year, linking to its page."
  attr :title, :map, required: true
  attr :progress, :any, default: nil

  def tile(assigns) do
    ~H"""
    <.link navigate={href(@title)} class="tile">
      <.art
        path={@title.poster_path}
        size="w342"
        progress={@progress && Progress.in_progress?(@progress) && @progress}
      />
      <p class="tile__title">{name(@title)}</p>
      <p class="tile__meta">
        {@title.year}<span :if={match?(%{finished: true}, @progress)}> · Watched</span>
      </p>
    </.link>
    """
  end

  def href(%Cinema.Catalog.Movie{id: id}), do: "/movies/#{id}"
  def href(%Cinema.Catalog.Show{id: id}), do: "/shows/#{id}"

  def name(%Cinema.Catalog.Movie{title: t}), do: t
  def name(%Cinema.Catalog.Show{name: n}), do: n
end
