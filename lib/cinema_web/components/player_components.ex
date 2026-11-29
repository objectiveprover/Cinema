defmodule CinemaWeb.PlayerComponents do
  @moduledoc "The player on its black band, and what the pages share about playing."
  use Phoenix.Component

  import CinemaWeb.CoreComponents, only: [modal: 1]
  import CinemaWeb.Format, only: [audio: 1, size: 1, version: 1]
  alias Cinema.Progress

  @doc """
  The `<video>`, which the `Player` hook drives (`phx-update="ignore"`, so
  page updates never touch it; a new title is loaded with `player:load`).

  A video split over several files plays one part at a time: `part` is
  `part_at/2`'s, so the player reports positions in the whole video, says
  it ended only after the last part, and pushes `part_ended` after the
  others.
  """
  attr :id, :string, default: "player"
  attr :src, :string, default: nil
  attr :poster, :string, default: nil
  attr :start, :float, default: 0.0
  attr :item, :string, default: nil
  attr :autoplay, :boolean, default: false
  attr :part, :map, default: nil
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
          {part_data(@part)}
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
          {[version(file), parts_label(file), audio(file.probe), size(total_size(file))]
          |> Enum.reject(&(&1 in [nil, ""]))
          |> Enum.join(" · ")}
        </option>
      </select>
    </form>
    """
  end

  defp parts_label(%{parts: [_, _ | _] = parts}), do: "#{length(parts)} parts"
  defp parts_label(_), do: nil

  defp total_size(%{parts: [_ | _] = parts}), do: parts |> Enum.map(&(&1.size || 0)) |> Enum.sum()
  defp total_size(file), do: file.size

  @doc "The stream URL of a file for a new playback session."
  def stream_src(nil), do: nil
  def stream_src(%{id: id}), do: "/stream/#{id}/#{Cinema.Stream.new_id()}/master.m3u8"

  @doc "Where to start: where it was left, unless it was finished."
  def start_at(progress),
    do: if(Progress.in_progress?(progress), do: progress.position, else: 0.0)

  defp part_data(nil), do: %{}

  defp part_data(part),
    do: %{
      "data-offset" => seconds_attr(part.offset),
      "data-total" => part.total && seconds_attr(part.total),
      "data-last" => to_string(part.last)
    }

  # "1200.0", not "1.2e3".
  defp seconds_attr(x), do: :erlang.float_to_binary(x * 1.0, [{:decimals, 3}, :compact])

  @doc """
  What `player:load` says about the part it loads (see `player/1`).
  """
  def part_event(nil), do: %{offset: 0.0, total: nil, last: true}
  def part_event(part), do: Map.take(part, [:offset, :total, :last])

  @doc """
  The part of a version that plays from `position` (seconds into the whole
  video): see `part_info/3`.
  """
  def part_at(version, position) do
    parts = Cinema.Catalog.version_parts(version)
    count = length(parts)

    {index, offset} =
      parts
      |> Enum.with_index()
      |> Enum.reduce_while({0, 0.0}, fn {part, i}, {_, offset} ->
        d = part.duration

        if i < count - 1 and is_number(d) and position >= offset + d,
          do: {:cont, {i + 1, offset + d}},
          else: {:halt, {i, offset}}
      end)

    part_info(version, index, max(position - offset, 0.0))
  end

  @doc """
  Part `index` (from 0) of a version, played from `start` seconds into it:
  `%{index, count, file, offset, start, total, last}`. `offset` is the
  seconds before it and `total` the whole video's duration, for a video in
  several parts (0.0 and nil for a whole file, whose duration the player
  reads itself).
  """
  def part_info(version, index, start) do
    parts = Cinema.Catalog.version_parts(version)
    count = length(parts)
    durations = Enum.map(parts, & &1.duration)

    {offset, total} =
      if count > 1 do
        before = durations |> Enum.take(index) |> Enum.map(&(&1 || 0.0)) |> Enum.sum()
        total = if Enum.all?(durations, &is_number/1), do: Enum.sum(durations) * 1.0
        {before * 1.0, total}
      else
        {0.0, nil}
      end

    %{
      index: index,
      count: count,
      file: Enum.at(parts, index),
      offset: offset,
      start: start * 1.0,
      total: total,
      last: index == count - 1
    }
  end

  @doc "\"Part 1 of 2\" for a video in several parts, else nil."
  def part_label(%{count: count, index: index}) when count > 1,
    do: "Part #{index + 1} of #{count}"

  def part_label(_), do: nil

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
