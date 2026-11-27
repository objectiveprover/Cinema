defmodule Cinema.Stream.PlanTest do
  use ExUnit.Case, async: true

  alias Cinema.Stream.Plan

  @dovi_filter ["-bsf:v", "filter_units=remove_types=62|63"]

  # A 4K HEVC 10-bit PQ stream as ffprobe describes it, with a Dolby Vision
  # configuration record of `profile` (nil: plain HDR10).
  defp probe(profile, extra \\ %{}) do
    dovi =
      if profile,
        do: [
          %{
            "side_data_type" => "DOVI configuration record",
            "dv_profile" => profile,
            "dv_level" => 6,
            "rpu_present_flag" => 1,
            "el_present_flag" => if(profile == 7, do: 1, else: 0),
            "bl_present_flag" => 1,
            "dv_bl_signal_compatibility_id" => if(profile == 5, do: 0, else: 1)
          }
        ],
        else: []

    %{
      "duration" => 60.0,
      "streams" => [
        %{
          "index" => 0,
          "codec_type" => "video",
          "codec_name" => "hevc",
          "profile" => "Main 10",
          "level" => 150,
          "pix_fmt" => "yuv420p10le",
          "color_transfer" => "smpte2084",
          "width" => 3840,
          "height" => 2160,
          "side_data_list" => dovi
        }
        |> Map.merge(extra)
      ]
    }
  end

  defp plan(profile, extra \\ %{}),
    do: Plan.build(probe(profile, extra), 1_000_000_000, keyframes: [0.0, 6.0, 12.0])

  defp video_args(plan, n),
    do: Cinema.Stream.ffmpeg_args(plan, :video, plan.video, "/x.mkv", n, Cinema.Stream.Encoder)

  defp has_filter?(args), do: Enum.chunk_every(args, 2, 1) |> Enum.member?(@dovi_filter)

  test "Dolby Vision 8.1 is copied as HDR10, its Dolby Vision layers dropped" do
    plan = plan(8)

    assert %{mode: :copy, dolby_vision: 8, range: "PQ", codecs: "hvc1.2.4.L150.B0"} =
             plan.video

    assert has_filter?(video_args(plan, 0))
    assert has_filter?(video_args(plan, 2))
  end

  test "Dolby Vision 7 is copied without its enhancement layer" do
    plan = plan(7)
    assert %{mode: :copy, dolby_vision: 7} = plan.video
    assert has_filter?(video_args(plan, 0))
  end

  test "Dolby Vision 5 has no HDR10 base layer, so it's transcoded" do
    assert %{mode: :transcode, codec: "h264"} = plan(5).video
  end

  test "plain HDR10 is copied untouched" do
    plan = plan(nil)
    assert %{mode: :copy, dolby_vision: nil, range: "PQ"} = plan.video
    refute "-bsf:v" in video_args(plan, 0)
  end

  test "copied HDR comes with an SDR transcode, listed after it" do
    plan = plan(8)

    assert %{mode: :transcode, hdr: true, codec: "h264", range: "SDR", width: 1920, height: 1080} =
             plan.sdr

    master = Plan.master(plan)

    assert [hdr, sdr] =
             Regex.scan(~r/#EXT-X-STREAM-INF:(.*)\n(.*)\n/, master, capture: :all_but_first)

    assert ["" <> attrs, "v/index.m3u8"] = hdr
    assert attrs =~ "VIDEO-RANGE=PQ" and attrs =~ "hvc1.2.4"
    assert ["" <> attrs, "sdr/index.m3u8"] = sdr
    assert attrs =~ "VIDEO-RANGE=SDR" and attrs =~ "avc1.640029" and attrs =~ "1920x1080"

    # It's cut where the copy is, so either variant's segments line up.
    args = Cinema.Stream.ffmpeg_args(plan, :sdr, plan.sdr, "/x.mkv", 1, Cinema.Stream.Encoder)

    assert ["-force_key_frames", "6.000,12.000"] =
             Enum.take(Enum.drop_while(args, &(&1 != "-force_key_frames")), 2)

    assert Enum.any?(args, &(&1 =~ "tonemap="))
  end

  test "SDR copies and transcodes have no SDR alternative" do
    assert plan(nil, %{"color_transfer" => "bt709"}).sdr == nil
    assert plan(5).sdr == nil
    refute Plan.master(plan(nil, %{"color_transfer" => "bt709"})) =~ "sdr/"
  end

  test "interlaced video is deinterlaced when transcoded" do
    mpeg2 = %{"codec_name" => "mpeg2video", "pix_fmt" => "yuv420p", "color_transfer" => nil}

    assert %{mode: :transcode, deinterlace: true} =
             plan(nil, Map.put(mpeg2, "field_order", "tt")).video

    assert %{deinterlace: false} =
             plan(nil, Map.put(mpeg2, "field_order", "progressive")).video
  end

  test "playback lasts as long as the video, even when the file runs on" do
    # The sample's video ends at 1:00:34.506; its audio runs 98 s longer.
    plan = plan(nil, %{"tags" => %{"DURATION" => "00:00:50.500000000"}})
    assert plan.duration == 50.5
    assert {_, start, len} = List.last(Plan.segments(plan))
    assert_in_delta start + len, 50.5, 0.001

    audio = %{index: 1, mode: :copy}
    args = Cinema.Stream.ffmpeg_args(plan, {:audio, 1}, audio, "/x.mkv", 1, Cinema.Stream.Encoder)

    assert ["-to", "50.500", "-copyts", "-i", "/x.mkv"] =
             Enum.drop_while(args, &(&1 != "-to")) |> Enum.take(5)
  end

  test "a stream's own length: ffprobe's duration or Matroska's tag" do
    assert Cinema.Probe.stream_duration(%{"duration" => "12.5"}) == 12.5

    assert Cinema.Probe.stream_duration(%{"tags" => %{"DURATION-eng" => "01:00:34.506000000"}}) ==
             3634.506

    assert Cinema.Probe.stream_duration(%{"tags" => %{"DURATION" => "garbage"}}) == nil
    assert Cinema.Probe.stream_duration(%{}) == nil
  end
end
