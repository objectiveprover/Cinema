defmodule Cinema.Stream.MP4 do
  @moduledoc """
  Just enough of the MP4 box format to cut ffmpeg's fragmented output into
  HLS segments (pure): split a byte stream into top-level boxes, read the
  track's timescale from the init (`moov`), read a fragment's start time
  (`tfdt`), and set its sequence number (`mfhd`).
  """

  @doc """
  Splits the complete top-level boxes off the front of `buffer`. Returns
  `{[{type, box_binary}], rest}`; `rest` is an incomplete box, if any.
  """
  def split(buffer, acc \\ [])

  def split(<<size::32, type::binary-4, _::binary>> = buffer, acc)
      when size >= 8 and byte_size(buffer) >= size do
    <<box::binary-size(^size), rest::binary>> = buffer
    split(rest, [{type, box} | acc])
  end

  def split(<<1::32, type::binary-4, size::64, _::binary>> = buffer, acc)
      when byte_size(buffer) >= size do
    <<box::binary-size(^size), rest::binary>> = buffer
    split(rest, [{type, box} | acc])
  end

  def split(buffer, acc), do: {Enum.reverse(acc), buffer}

  # The children of a container box's body.
  defp children(<<size::32, type::binary-4, rest::binary>>) when size >= 8 do
    body_size = size - 8
    <<body::binary-size(^body_size), tail::binary>> = rest
    [{type, body} | children(tail)]
  end

  defp children(_), do: []

  defp body(<<_size::32, _type::binary-4, body::binary>>), do: body

  defp child(container_body, path) do
    Enum.reduce_while(path, container_body, fn type, data ->
      case List.keyfind(children(data), type, 0) do
        {^type, body} -> {:cont, body}
        nil -> {:halt, nil}
      end
    end)
  end

  @doc "The timescale of the (first) track, from an init segment's `moov`."
  def timescale(moov_box) do
    case child(body(moov_box), ["trak", "mdia", "mdhd"]) do
      <<1, _flags::24, _created::64, _modified::64, scale::32, _::binary>> -> scale
      <<0, _flags::24, _created::32, _modified::32, scale::32, _::binary>> -> scale
      nil -> nil
    end
  end

  @doc "A fragment's base decode time, in timescale units (from its `moof`)."
  def decode_time(moof_box) do
    case child(body(moof_box), ["traf", "tfdt"]) do
      <<1, _flags::24, time::64, _::binary>> -> time
      <<0, _flags::24, time::32, _::binary>> -> time
      nil -> nil
    end
  end

  @doc "The `moof` with its `mfhd` (always its first child) sequence number set to `n`."
  def put_sequence(
        <<size::32, "moof", 16::32, "mfhd", version_flags::binary-4, _old::32, rest::binary>>,
        n
      ),
      do: <<size::32, "moof", 16::32, "mfhd", version_flags::binary, n::32, rest::binary>>
end
