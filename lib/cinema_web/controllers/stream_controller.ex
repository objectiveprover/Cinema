defmodule CinemaWeb.StreamController do
  @moduledoc "Serves HLS playlists, segments and subtitles (see `Cinema.Stream`)."
  use CinemaWeb, :controller

  alias Cinema.{Repo, Stream, Subtitles}
  alias Cinema.Catalog.MediaFile
  alias Cinema.Stream.Plan

  @playlist "application/vnd.apple.mpegurl"

  def master(conn, params),
    do: with_plan(conn, params, &send_text(&1, @playlist, Plan.master(&2)))

  def video_playlist(conn, params),
    do: with_plan(conn, params, &send_text(&1, @playlist, Plan.media_playlist(&2)))

  def sdr_playlist(conn, params) do
    with_plan(conn, params, fn conn, plan ->
      if plan.sdr,
        do: send_text(conn, @playlist, Plan.media_playlist(plan)),
        else: send_resp(conn, 404, "")
    end)
  end

  def audio_playlist(conn, %{"track" => track} = params) do
    with_plan(conn, params, fn conn, plan ->
      if Enum.any?(plan.audio, &(to_string(&1.index) == track)),
        do: send_text(conn, @playlist, Plan.media_playlist(plan)),
        else: send_resp(conn, 404, "")
    end)
  end

  def subtitle_playlist(conn, params),
    do: with_plan(conn, params, &send_text(&1, @playlist, Plan.subtitle_playlist(&2)))

  def subtitles(conn, %{"file" => file_id, "track" => track}) do
    with %MediaFile{} = file <- Repo.get(MediaFile, file_id),
         {:ok, vtt} <- Subtitles.vtt(file, track) do
      send_text(conn, "text/vtt", Plan.timestamp_map(vtt))
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  def init(conn, params),
    do: with_session(conn, params, &Stream.init_segment(&1, key(conn, params)), "init")

  def segment(conn, %{"n" => name} = params) do
    case Integer.parse(name) do
      {n, ".m4s"} ->
        with_session(conn, params, &Stream.segment(&1, key(conn, params), n), "segment")

      _ ->
        send_resp(conn, 404, "")
    end
  end

  defp key(_conn, %{"track" => track}), do: {:audio, String.to_integer(track)}
  defp key(conn, _params), do: conn.assigns[:video] || :video

  defp with_plan(conn, %{"file" => file, "session" => session}, respond) do
    case Stream.session(session, file) do
      {:ok, pid} -> respond.(conn, Stream.plan(pid))
      {:error, _} -> send_resp(conn, 404, "")
    end
  end

  defp with_session(conn, %{"file" => file, "session" => session} = params, fetch, _what) do
    with {:ok, pid} <- Stream.session(session, file),
         {:ok, path} <- fetch.(pid) do
      type = if Map.has_key?(params, "track"), do: "audio/mp4", else: "video/mp4"

      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_content_type(type, nil)
      |> send_file(200, path)
    else
      {:error, :superseded} -> send_resp(conn, 503, "")
      {:error, :not_found} -> send_resp(conn, 404, "")
      {:error, _} -> send_resp(conn, 500, "")
    end
  catch
    :exit, _ -> send_resp(conn, 503, "")
  end

  defp send_text(conn, type, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type(type, nil)
    |> send_resp(200, body)
  end
end
