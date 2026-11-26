defmodule Cinema.Stream.MP4Test do
  use ExUnit.Case, async: true

  alias Cinema.Stream.MP4

  defp box(type, body), do: <<byte_size(body) + 8::32, type::binary, body::binary>>

  test "split keeps incomplete boxes for later" do
    a = box("ftyp", "isom")
    b = box("moov", "xxxx")
    {boxes, rest} = MP4.split(a <> binary_part(b, 0, 5))
    assert boxes == [{"ftyp", a}]
    assert rest == binary_part(b, 0, 5)
    assert {[{"moov", ^b}], ""} = MP4.split(rest <> binary_part(b, 5, byte_size(b) - 5))
  end

  test "timescale, decode time and sequence numbers" do
    mdhd = box("mdhd", <<0, 0::24, 0::32, 0::32, 90_000::32, 0::32>>)
    moov = box("moov", box("trak", box("mdia", mdhd)))
    assert MP4.timescale(moov) == 90_000

    moof =
      box(
        "moof",
        box("mfhd", <<0::32, 7::32>>) <>
          box("traf", box("tfhd", <<0::64>>) <> box("tfdt", <<1, 0::24, 1_800_000::64>>))
      )

    assert MP4.decode_time(moof) == 1_800_000

    renumbered = MP4.put_sequence(moof, 42)
    assert byte_size(renumbered) == byte_size(moof)
    assert MP4.decode_time(renumbered) == 1_800_000
    assert :binary.match(renumbered, <<42::32>>) != :nomatch
  end
end
