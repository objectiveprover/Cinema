defmodule Cinema.Stream.EncoderTest do
  use ExUnit.Case, async: true

  alias Cinema.Stream.Encoder

  @device "/dev/dri/renderD128"

  defp v(opts), do: Map.merge(%{index: 0, hdr: false, deinterlace: false}, Map.new(opts))
  defp vf(out), do: out |> Enum.drop_while(&(&1 != "-vf")) |> Enum.at(1)

  test "VAAPI names one device for decoding and the filters" do
    {pre, out} = Encoder.video_args(:vaapi, v([]), @device)

    assert Enum.take(pre, 4) == [
             "-init_hw_device",
             "vaapi=va:#{@device}",
             "-filter_hw_device",
             "va"
           ]

    assert "-hwaccel_output_format" in pre
    assert vf(out) =~ "hwupload,scale_vaapi"
    assert "h264_vaapi" in out
  end

  test "VAAPI tone-maps and deinterlaces on the CPU between decoding and encoding" do
    for opts <- [[hdr: true], [deinterlace: true]] do
      {pre, out} = Encoder.video_args(:vaapi, v(opts), @device)

      assert "-filter_hw_device" in pre
      refute "-hwaccel_output_format" in pre
      assert vf(out) =~ ~r/format=nv12,hwupload$/
      refute vf(out) =~ "_vaapi"
    end

    {_, out} = Encoder.video_args(:vaapi, v(hdr: true), @device)
    assert vf(out) =~ "tonemap=hable"
    {_, out} = Encoder.video_args(:vaapi, v(deinterlace: true), @device)
    assert vf(out) =~ ~r/^bwdif=/
  end

  test "the CPU encoder deinterlaces, scales and tone-maps in that order" do
    {[], out} = Encoder.video_args(:software, v(hdr: true, deinterlace: true), @device)
    assert vf(out) =~ ~r/^bwdif=.*,scale=.*,zscale=.*tonemap=hable/
  end
end
