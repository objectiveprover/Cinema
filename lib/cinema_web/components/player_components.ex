defmodule CinemaWeb.PlayerComponents do
  @moduledoc "The player on its black band, and what the pages share about playing."
  use Phoenix.Component

  import CinemaWeb.CoreComponents, only: [modal: 1]
  import CinemaWeb.Format, only: [audio: 1, size: 1, version: 1]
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

  @doc """
  The Subtitles popup for the file in the player (see
  `CinemaWeb.SubtitlesComponent`): its subtitles to pick the one on screen,
  then OpenSubtitles. It pushes `close_subtitles` to close.
  """
  attr :file, :map, required: true
  attr :title, :string, required: true
  attr :showing, :string, default: nil

  def subtitles_modal(assigns) do
    ~H"""
    <.modal id="subtitles-modal" title="Subtitles" on_close="close_subtitles">
      <:subtitle>{@title}</:subtitle>
      <div class="modal__body">
        <.live_component
          module={CinemaWeb.SubtitlesComponent}
          id={"subtitles-#{@file.id}"}
          file={@file}
          showing={@showing}
        />
      </div>
      <div class="modal__actions">
        <button type="button" class="link-button" phx-click="close_subtitles">Close</button>
      </div>
    </.modal>
    """
  end

  @doc """
  The version dropdown: every version of the video in the player, best
  first, to pick the one that plays. Changing it pushes `version` with the
  file's id as `file_id`.
  """
  attr :versions, :list, required: true
  attr :current, :map, required: true

  def version_select(assigns) do
    ~H"""
    <form id="version-form" phx-change="version">
      <select class="select select--inline" name="file_id" aria-label="Version">
        <option
          :for={file <- @versions}
          value={file.id}
          selected={file.id == @current.id}
        >
          {[version(file), audio(file.probe), size(file.size)]
          |> Enum.reject(&(&1 in [nil, ""]))
          |> Enum.join(" · ")}
        </option>
      </select>
    </form>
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
