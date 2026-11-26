defmodule Cinema.Stream.Keyframes do
  @moduledoc """
  Where copied video can be cut: a keyframe near every 6 s mark.

  Seeking to each mark and reading one packet lands on a keyframe through
  the container's index, so this reads a few bytes per mark instead of the
  whole file (a 2-hour film takes well under a second). The result is
  stored with the file, so it's the same every time the file is played.
  """

  @step 6.0

  def scan(path, stream_index, duration) do
    marks = 0 |> Stream.iterate(&(&1 + @step)) |> Enum.take_while(&(&1 < duration))

    intervals =
      Enum.map_join(marks, ",", &"#{:erlang.float_to_binary(&1 * 1.0, decimals: 3)}%+#1")

    args =
      ~w(-v error -select_streams) ++
        [
          "#{stream_index}",
          "-read_intervals",
          intervals,
          "-show_entries",
          "packet=pts_time,flags",
          "-of",
          "csv=p=0",
          path
        ]

    case Cinema.Cmd.run(Cinema.Settings.get(:ffprobe_path), args, timeout: 120_000) do
      {out, 0} -> {:ok, parse(out)}
      {_, status} -> {:error, "keyframe scan failed (#{inspect(status)})"}
    end
  end

  @doc "Keyframe times from ffprobe's `pts_time,flags` lines (pure)."
  def parse(out) do
    out
    |> String.split("\n", trim: true)
    |> Enum.flat_map(fn line ->
      with [pts, flags | _] <- String.split(line, ","),
           true <- String.starts_with?(flags, "K"),
           {t, _} <- Float.parse(pts) do
        [t]
      else
        _ -> []
      end
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end
end
