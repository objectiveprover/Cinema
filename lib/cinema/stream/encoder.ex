defmodule Cinema.Stream.Encoder do
  @moduledoc """
  Which H.264 encoder transcoding uses: VAAPI, Quick Sync or the CPU
  (libx264). With the `auto` setting, VAAPI and then QSV are tried by
  encoding a moment of test pattern; the first that works is used. The
  answer is kept until the settings change.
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

  defp works?(kind, device) do
    args =
      ~w(-v error -nostdin) ++
        init(kind, device) ++
        ~w(-f lavfi -i testsrc=size=320x240:rate=24 -t 0.3 -vf) ++
        [upload(kind), "-c:v", codec(kind), "-f", "null", "-"]

    match?(
      {_, 0},
      Cinema.Cmd.run(Settings.get(:ffmpeg_path), args, stderr_to_stdout: true, timeout: 15_000)
    )
  rescue
    _ -> false
  end

  defp init(:vaapi, device),
    do: ["-init_hw_device", "vaapi=hw:#{device}", "-filter_hw_device", "hw"]

  defp init(:qsv, _device), do: ["-init_hw_device", "qsv=hw", "-filter_hw_device", "hw"]

  defp upload(:vaapi), do: "format=nv12,hwupload"
  defp upload(:qsv), do: "format=nv12,hwupload=extra_hw_frames=64"

  defp codec(:vaapi), do: "h264_vaapi"
  defp codec(:qsv), do: "h264_qsv"

  @doc """
  ffmpeg arguments that encode video stream `index` to H.264 (at most
  1080p, SDR): `{input_args, output_args}`.
  """
  def video_args(:software, index, hdr?) do
    filters =
      ["scale=w=-2:h='min(ih,1080)'"] ++
        if(hdr?, do: [tonemap_software()], else: ["format=yuv420p"])

    {[],
     [
       "-map",
       "0:#{index}",
       "-vf",
       Enum.join(filters, ","),
       "-c:v",
       "libx264",
       "-preset",
       "veryfast",
       "-crf",
       "21"
     ] ++
       ~w(-profile:v high -level:v 4.1 -forced-idr 1)}
  end

  def video_args(:vaapi, index, hdr?) do
    device = Settings.get(:hwaccel_device)
    tonemap = if hdr?, do: ",tonemap_vaapi=format=nv12:t=bt709:m=bt709:p=bt709", else: ""

    {["-hwaccel", "vaapi", "-hwaccel_device", device, "-hwaccel_output_format", "vaapi"],
     [
       "-map",
       "0:#{index}",
       "-vf",
       "format=nv12|vaapi,hwupload#{tonemap},scale_vaapi=w=-2:h='min(ih,1080)':format=nv12"
     ] ++
       ~w(-c:v h264_vaapi -profile:v high -rc_mode VBR -b:v 12M -maxrate 18M)}
  end

  def video_args(:qsv, index, hdr?) do
    filters =
      ["scale=w=-2:h='min(ih,1080)'"] ++
        if(hdr?, do: [tonemap_software()], else: []) ++
        ["format=nv12", "hwupload=extra_hw_frames=64"]

    {["-init_hw_device", "qsv=hw", "-filter_hw_device", "hw"],
     ["-map", "0:#{index}", "-vf", Enum.join(filters, ",")] ++
       ~w(-c:v h264_qsv -profile:v high -preset veryfast -global_quality 23 -forced_idr 1)}
  end

  defp tonemap_software,
    do:
      "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
end
