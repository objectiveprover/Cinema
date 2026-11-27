defmodule Cinema.Stream.Encoder do
  @moduledoc """
  Which H.264 encoder transcoding uses: VAAPI, Quick Sync or the CPU
  (libx264). With the `auto` setting, VAAPI and then QSV are tried by
  running the very arguments playback would use on a moment of MPEG-2
  test pattern; the first that works is used. The answer is kept until
  the settings change.

  Hardware decodes, scales and encodes. What drivers often can't do
  (tone-mapping HDR to SDR, deinterlacing) is done on the CPU between
  decoding and encoding.
  """
  require Logger
  alias Cinema.Settings

  @doc "`:vaapi`, `:qsv` or `:software`, for the current settings."
  def current do
    key =
      {__MODULE__, Settings.get(:hwaccel), Settings.get(:hwaccel_device),
       Settings.get(:ffmpeg_path)}

    case :persistent_term.get(key, nil) do
      nil ->
        choice = choose(Settings.get(:hwaccel), Settings.get(:hwaccel_device))
        Logger.info("transcoding with #{choice}")
        :persistent_term.put(key, choice)
        choice

      choice ->
        choice
    end
  end

  defp choose("none", _device), do: :software
  defp choose("vaapi", device), do: if(works?(:vaapi, device), do: :vaapi, else: :software)
  defp choose("qsv", device), do: if(works?(:qsv, device), do: :qsv, else: :software)

  defp choose("auto", device) do
    Enum.find([:vaapi, :qsv], :software, &works?(&1, device))
  end

  # Both routes through the hardware (all on the GPU, and with CPU filters
  # in between) must work on a real decode, not just an encode.
  defp works?(kind, device) do
    with {:ok, clip} <- test_clip() do
      [%{hdr: false, deinterlace: false}, %{hdr: false, deinterlace: true}]
      |> Enum.all?(fn v ->
        {pre, out} = video_args(kind, Map.put(v, :index, 0), device)
        args = ~w(-v error -nostdin) ++ pre ++ ["-i", clip] ++ out ++ ~w(-f null -)

        match?(
          {_, 0},
          Cinema.Cmd.run(Settings.get(:ffmpeg_path), args,
            stderr_to_stdout: true,
            timeout: 15_000
          )
        )
      end)
    end
  rescue
    _ -> false
  end

  defp test_clip do
    path = Path.join(Cinema.Paths.cache_dir(), "encoder-test.ts")
    File.mkdir_p!(Path.dirname(path))

    args =
      ~w(-v error -nostdin -y -f lavfi -i testsrc=size=320x240:rate=24 -t 0.5 -c:v mpeg2video) ++
        [path]

    case Cinema.Cmd.run(Settings.get(:ffmpeg_path), args, stderr_to_stdout: true) do
      {_, 0} -> {:ok, path}
      _ -> :error
    end
  end

  @doc """
  Who does what when transcoding with `kind`, as `[{"GPU" | "CPU", work}]`,
  matching `video_args/3`.
  """
  def work(:vaapi),
    do: [{"GPU", "Decodes, scales and encodes"}, {"CPU", "Tone-maps HDR and deinterlaces"}]

  def work(:qsv),
    do: [{"GPU", "Encodes"}, {"CPU", "Decodes, scales, tone-maps HDR and deinterlaces"}]

  def work(:software), do: [{"CPU", "Decodes, scales, tone-maps HDR, deinterlaces and encodes"}]

  @doc """
  ffmpeg arguments that encode a video stream to H.264 (at most 1080p,
  SDR): `{input_args, output_args}`. `v` is the stream's plan: `:index`,
  `:hdr` (tone-map to SDR) and `:deinterlace`.
  """
  def video_args(:vaapi, v), do: video_args(:vaapi, v, Settings.get(:hwaccel_device))
  def video_args(kind, v), do: video_args(kind, v, nil)

  @doc "`video_args/2` with the VAAPI device given."
  def video_args(:software, v, _device) do
    {[],
     ["-map", "0:#{v.index}", "-vf", Enum.join(cpu_filters(v), ",")] ++
       ~w(-c:v libx264 -preset veryfast -crf 21 -profile:v high -level:v 4.1 -forced-idr 1)}
  end

  def video_args(:vaapi, v, device) do
    # One device for the decoder and the filters: frames the GPU can't
    # decode arrive in memory, and `hwupload` needs to know where to go.
    init = ["-init_hw_device", "vaapi=va:#{device}", "-filter_hw_device", "va"]
    decode = ["-hwaccel", "vaapi", "-hwaccel_device", "va"]
    encode = ~w(-c:v h264_vaapi -profile:v high -rc_mode VBR -b:v 12M -maxrate 18M)

    if cpu_work?(v) do
      # Decoded frames come back to memory for the CPU filters.
      filters = cpu_filters(v) ++ ["format=nv12", "hwupload"]
      {init ++ decode, ["-map", "0:#{v.index}", "-vf", Enum.join(filters, ",")] ++ encode}
    else
      {init ++ decode ++ ~w(-hwaccel_output_format vaapi),
       [
         "-map",
         "0:#{v.index}",
         "-vf",
         "format=nv12|vaapi,hwupload,scale_vaapi=w=-2:h='min(ih,1080)':format=nv12"
       ] ++ encode}
    end
  end

  def video_args(:qsv, v, _device) do
    filters = cpu_filters(v) ++ ["format=nv12", "hwupload=extra_hw_frames=64"]

    {["-init_hw_device", "qsv=hw", "-filter_hw_device", "hw"],
     ["-map", "0:#{v.index}", "-vf", Enum.join(filters, ",")] ++
       ~w(-c:v h264_qsv -profile:v high -preset veryfast -global_quality 23 -forced_idr 1)}
  end

  defp cpu_work?(v), do: v.hdr or v.deinterlace

  # Deinterlace, scale to at most 1080p, then tone-map HDR or settle on
  # 8-bit 4:2:0.
  defp cpu_filters(v) do
    if(v.deinterlace, do: ["bwdif=mode=send_frame:deint=interlaced"], else: []) ++
      ["scale=w=-2:h='min(ih,1080)'"] ++
      if(v.hdr, do: [tonemap_software()], else: ["format=yuv420p"])
  end

  defp tonemap_software,
    do:
      "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
end
