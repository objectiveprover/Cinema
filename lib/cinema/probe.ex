defmodule Cinema.Probe do
  @moduledoc "What's inside a video file, from ffprobe."

  @doc """
  Probes `path`. Returns a summary (duration, the title stored in the file,
  the video stream, audio and subtitle tracks) and ffprobe's full output
  under `:raw`.
  """
  def run(path) do
    args = ~w(-v error -print_format json -show_format -show_streams) ++ [path]

    case Cinema.Cmd.run(Cinema.Settings.get(:ffprobe_path), args,
           stderr_to_stdout: false,
           timeout: 60_000
         ) do
      {json, 0} -> {:ok, summarize(JSON.decode!(json))}
      {_, :timeout} -> {:error, "ffprobe timed out"}
      {_, status} -> {:error, "ffprobe failed (exit #{status})"}
    end
  rescue
    e in ErlangError -> {:error, "can't run ffprobe: #{Exception.message(e)}"}
  end

  @doc "The summary of ffprobe's JSON output (pure)."
  def summarize(%{"streams" => streams} = raw) do
    video =
      Enum.find(
        streams,
        &(&1["codec_type"] == "video" and get_in(&1, ["disposition", "attached_pic"]) != 1)
      )

    %{
      duration: duration(raw, video),
      title: title(raw),
      video: video && video_info(video),
      audio: for(s <- streams, s["codec_type"] == "audio", do: track(s)),
      subtitles: for(s <- streams, s["codec_type"] == "subtitle", do: track(s)),
      raw: raw
    }
  end

  # The container's title (Matroska's segment title, MP4's ©nam), as some
  # files name their episode or film; the tag's case varies by muxer.
  defp title(raw) do
    (get_in(raw, ["format", "tags"]) || %{})
    |> Enum.find_value(fn {k, v} -> String.downcase(k) == "title" && v end)
    |> case do
      text when is_binary(text) -> if String.trim(text) != "", do: String.trim(text)
      _ -> nil
    end
  end

  # The video's own length: some files run on past it (an audio track
  # longer than the film), and playback ends with the picture.
  defp duration(raw, video) do
    (video && stream_duration(video)) || parse_float(get_in(raw, ["format", "duration"]))
  end

  @doc """
  A stream's own length in seconds, from ffprobe's `duration` (MP4) or
  Matroska's `DURATION` tag; nil when neither is there (pure).
  """
  def stream_duration(stream) do
    tag =
      (stream["tags"] || %{})
      |> Enum.find_value(fn {k, v} -> String.starts_with?(k, "DURATION") && v end)

    parse_float(stream["duration"]) || clock_seconds(tag)
  end

  defp clock_seconds(text) when is_binary(text) do
    with [h, m, s] <- String.split(text, ":"),
         {h, ""} <- Integer.parse(h),
         {m, ""} <- Integer.parse(m),
         {s, ""} <- Float.parse(s) do
      h * 3600 + m * 60 + s
    else
      _ -> nil
    end
  end

  defp clock_seconds(_), do: nil

  defp parse_float(nil), do: nil

  defp parse_float(text) do
    case Float.parse(to_string(text)) do
      {f, _} -> f
      :error -> nil
    end
  end

  defp video_info(s) do
    %{
      index: s["index"],
      codec: s["codec_name"],
      profile: s["profile"],
      pix_fmt: s["pix_fmt"],
      width: s["width"],
      height: s["height"],
      hdr: s["color_transfer"] in ["smpte2084", "arib-std-b67"],
      dolby_vision: dolby_vision(s)
    }
  end

  defp dolby_vision(s) do
    (s["side_data_list"] || [])
    |> Enum.find_value(&(&1["side_data_type"] =~ "DOVI" && &1["dv_profile"]))
  end

  defp track(s) do
    tags = s["tags"] || %{}
    disposition = s["disposition"] || %{}

    %{
      index: s["index"],
      codec: s["codec_name"],
      channels: s["channels"],
      language: tags["language"],
      title: tags["title"],
      default: disposition["default"] == 1,
      forced: disposition["forced"] == 1,
      hearing_impaired: disposition["hearing_impaired"] == 1
    }
  end

  @doc "A short label for a resolution: 2160p, 1080p, 720p, 480p or SD."
  def resolution_label(%{width: w, height: h}) when is_integer(w) and is_integer(h) do
    cond do
      w >= 3200 or h >= 1600 -> "2160p"
      w >= 1800 or h >= 1000 -> "1080p"
      w >= 1200 or h >= 700 -> "720p"
      h >= 470 -> "480p"
      true -> "SD"
    end
  end

  def resolution_label(_), do: nil
end
