defmodule CinemaWeb.PlayerComponents do
  @moduledoc "The player on its black band, and what the pages share about playing."
  use Phoenix.Component

  alias Cinema.Progress

  @doc """
  The `<video>`, which the `Player` hook drives (`phx-update="ignore"`, so
  page updates never touch it; a new title is loaded with `player:load`).
  """
  attr :id, :string, default: "player"
  attr :src, :string, default: nil
  attr :poster, :string, default: nil
  attr :start, :float, default: 0.0
  attr :item, :string, default: nil
  attr :autoplay, :boolean, default: false
  slot :overlay

  def player(assigns) do
    ~H"""
    <div class="screen">
      <div class="screen__frame">
        <video
          id={@id}
          phx-hook="Player"
          phx-update="ignore"
          controls
          playsinline
          preload="metadata"
          poster={@poster}
          data-src={@src}
          data-start={@start}
          data-item={@item}
          data-autoplay={to_string(@autoplay)}
        ></video>
        {render_slot(@overlay)}
      </div>
    </div>
    """
  end

  @doc "The stream URL of a file for a new playback session."
  def stream_src(nil), do: nil
  def stream_src(%{id: id}), do: "/stream/#{id}/#{Cinema.Stream.new_id()}/master.m3u8"

  @doc "Where to start: where it was left, unless it was finished."
  def start_at(progress),
    do: if(Progress.in_progress?(progress), do: progress.position, else: 0.0)

  @doc """
  Records a position reported by the player (`item` is `movie:<id>` or
  `episode:<id>`). Returns `{type, id, ended}` or `:error`.
  """
  def record(%{"item" => item, "position" => position, "duration" => duration} = params) do
    with [type, id] when type in ~w(movie episode) <- String.split(to_string(item), ":"),
         {id, ""} <- Integer.parse(id),
         true <- is_number(position) and is_number(duration) and duration > 0 do
      ended = params["ended"] == true
      Progress.record(type, id, position * 1.0, duration * 1.0, ended)
      {type, id, ended}
    else
      _ -> :error
    end
  end

  def record(_), do: :error
end
