defmodule Cinema.StreamTest do
  use CinemaWeb.ConnCase
  use Oban.Testing, repo: Cinema.Repo, engine: Oban.Engines.Lite, notifier: Oban.Notifiers.PG

  import Cinema.LibraryFixtures
  import Ecto.Query
  alias Cinema.Catalog.MediaFile
  alias Cinema.{Repo, Stream}

  @moduletag timeout: 120_000

  setup_all do
    ensure_clips()
  end

  setup do
    fresh_media()

    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Cinema.Stream.Sessions),
          do: DynamicSupervisor.terminate_child(Cinema.Stream.Sessions, pid)
    end)

    :ok
  end

  defp import_clip(clip, release) do
    drop("Movies", [{release, {:clip, clip}}])
    %{status: "done"} = import!("Movies", release)
    Repo.one!(from f in MediaFile, where: f.role == "movie", order_by: [desc: f.id], limit: 1)
  end

  defp base(file, session), do: "/stream/#{file.id}/#{session}"

  defp fetch!(conn, path) do
    conn = get(conn, path)
    assert conn.status == 200, "#{path}: #{conn.status}"
    conn.resp_body
  end

  defp segment_names(playlist),
    do: playlist |> String.split("\n") |> Enum.filter(&String.ends_with?(&1, ".m4s"))

  # init + segments as one file; ffmpeg must decode it without complaint.
  defp assemble!(dir, name, init, segments) do
    path = Path.join(dir, name)
    File.write!(path, [init | segments])

    {out, status} =
      System.cmd("ffmpeg", ~w(-v error -i #{path} -f null -), stderr_to_stdout: true)

    assert status == 0 and out == "", out
    path
  end

  defp packet_times(path) do
    {out, 0} =
      System.cmd("ffprobe", ~w(-v error -show_entries packet=pts_time -of csv=p=0 #{path}))

    out |> String.split("\n", trim: true) |> Enum.map(&elem(Float.parse(&1), 0)) |> Enum.sort()
  end

  @tag :tmp_dir
  test "copied H.264: continuous, and a seek produces the same segments", %{
    conn: conn,
    tmp_dir: dir
  } do
    file = import_clip("h264.mkv", "Heat.1995.mkv")

    master = fetch!(conn, base(file, "first-session") <> "/master.m3u8")
    assert master =~ ~s(CODECS="avc1.64)
    assert master =~ "mp4a.40.2"
    assert master =~ ~s(LANGUAGE="en")
    assert master =~ "VIDEO-RANGE=SDR"

    playlist = fetch!(conn, base(file, "first-session") <> "/v/index.m3u8")
    names = segment_names(playlist)
    assert length(names) >= 3
    assert playlist =~ "#EXT-X-ENDLIST"

    init = fetch!(conn, base(file, "first-session") <> "/v/init.mp4")
    sequential = for name <- names, do: fetch!(conn, base(file, "first-session") <> "/v/" <> name)
    path = assemble!(dir, "all.mp4", init, sequential)

    times = packet_times(path)
    assert_in_delta hd(times), 10.0, 0.2
    assert_in_delta List.last(times), 30.0, 0.2

    assert times |> Enum.chunk_every(2, 1, :discard) |> Enum.all?(fn [a, b] -> b - a < 0.1 end),
           "no gaps"

    # A new session that starts at the third segment, as after a seek.
    jumped =
      for name <- Enum.drop(names, 2),
          do: fetch!(conn, base(file, "second-session") <> "/v/" <> name)

    assert jumped == Enum.drop(sequential, 2)
    assert fetch!(conn, base(file, "second-session") <> "/v/init.mp4") == init
  end

  @tag :tmp_dir
  test "copied HEVC 10-bit with two audio tracks", %{conn: conn, tmp_dir: dir} do
    file = import_clip("hevc10.mkv", "Alien.1979.mkv")
    master = fetch!(conn, base(file, "hevc-session") <> "/master.m3u8")
    assert master =~ "hvc1.2.4."
    assert master =~ "ac-3"
    assert master =~ ~s(NAME="English) and master =~ ~s(NAME="Japanese)
    assert [_, _] = Regex.scan(~r/TYPE=AUDIO/, master)

    names = segment_names(fetch!(conn, base(file, "hevc-session") <> "/v/index.m3u8"))
    init = fetch!(conn, base(file, "hevc-session") <> "/v/init.mp4")
    video = for name <- names, do: fetch!(conn, base(file, "hevc-session") <> "/v/" <> name)
    path = assemble!(dir, "hevc.mp4", init, video)

    {tag, 0} =
      System.cmd(
        "ffprobe",
        ~w(-v error -show_entries stream=codec_tag_string,pix_fmt -of csv=p=0 #{path})
      )

    assert tag =~ "hvc1,yuv420p10le"

    # Audio: segments of the second track, from a seek, decode too.
    audio_names = segment_names(fetch!(conn, base(file, "hevc-session") <> "/a/2/index.m3u8"))
    assert audio_names == names
    audio_init = fetch!(conn, base(file, "hevc-session") <> "/a/2/init.mp4")
    audio = for name <- names, do: fetch!(conn, base(file, "hevc-session") <> "/a/2/" <> name)
    audio_path = assemble!(dir, "audio.mp4", audio_init, audio)
    times = packet_times(audio_path)
    assert_in_delta hd(times), 10.0, 0.1
    assert List.last(times) > 29.5
  end

  @tag :tmp_dir
  test "copied HDR10 has an SDR alternative cut at the same places", %{conn: conn, tmp_dir: dir} do
    file = import_clip("hdr10.mkv", "Heat.1995.mkv")
    base = base(file, "hdr-session")
    master = fetch!(conn, base <> "/master.m3u8")
    assert master =~ "VIDEO-RANGE=PQ"
    assert master =~ ~r/VIDEO-RANGE=SDR.*\nsdr\/index.m3u8/

    names = segment_names(fetch!(conn, base <> "/v/index.m3u8"))
    assert segment_names(fetch!(conn, base <> "/sdr/index.m3u8")) == names

    init = fetch!(conn, base <> "/sdr/init.mp4")
    sdr = for name <- names, do: fetch!(conn, base <> "/sdr/" <> name)
    path = assemble!(dir, "sdr.mp4", init, sdr)

    {info, 0} =
      System.cmd(
        "ffprobe",
        ~w(-v error -show_entries stream=codec_name,pix_fmt,color_transfer -of csv=p=0 #{path})
      )

    assert info =~ "h264,yuv420p,bt709"
    assert_in_delta hd(packet_times(path)), 10.0, 0.1
  end

  @tag :tmp_dir
  test "transcoded MPEG-4 with FLAC: a 6 s grid, keyframes forced on it", %{
    conn: conn,
    tmp_dir: dir
  } do
    file = import_clip("mpeg4.mkv", "The.Matrix.1999.mkv")
    master = fetch!(conn, base(file, "trans-session") <> "/master.m3u8")
    assert master =~ ~s(CODECS="avc1.640029,mp4a.40.2")

    playlist = fetch!(conn, base(file, "trans-session") <> "/v/index.m3u8")
    assert playlist =~ "#EXTINF:6.000,"
    names = segment_names(playlist)

    init = fetch!(conn, base(file, "trans-session") <> "/v/init.mp4")
    segments = for name <- names, do: fetch!(conn, base(file, "trans-session") <> "/v/" <> name)
    assemble!(dir, "trans.mp4", init, segments)

    # Starting at segment 2 (12 s), the first frame is at 12 s.
    later = fetch!(conn, base(file, "trans-seek") <> "/v/2.m4s")

    path =
      assemble!(dir, "seek.mp4", fetch!(conn, base(file, "trans-seek") <> "/v/init.mp4"), [later])

    assert_in_delta hd(packet_times(path)), 22.0, 0.1
  end

  test "subtitles are WebVTT on the video's timeline", %{conn: conn} do
    drop("Movies", [
      {"Heat.1995/Heat.1995.mkv", {:clip, "h264.mkv"}},
      {"Heat.1995/Heat.1995.en.srt", "1\n00:00:01,000 --> 00:00:02,500\nHello\n"}
    ])

    %{status: "done"} = import!("Movies", "Heat.1995")
    file = Repo.get_by!(MediaFile, role: "movie")

    master = fetch!(conn, base(file, "subs-session") <> "/master.m3u8")
    assert [_, track] = Regex.run(~r{URI="s/([^/]+)/index.m3u8"}, master)

    assert master =~
             ~s(TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",AUTOSELECT=YES,DEFAULT=YES)

    vtt = fetch!(conn, base(file, "subs-session") <> "/s/#{track}/subtitles.vtt")
    assert vtt =~ "X-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000"
    assert vtt =~ "00:01.000 --> 00:02.500"
    assert vtt =~ "Hello"
  end

  test "ffmpeg waits while the player is far behind, and carries on when it catches up", %{
    conn: conn
  } do
    Application.put_env(:cinema, :stream_window, 2048)
    on_exit(fn -> Application.delete_env(:cinema, :stream_window) end)

    file = import_clip("long.mkv", "Heat.1995.mkv")
    names = segment_names(fetch!(conn, base(file, "paced-session") <> "/v/index.m3u8"))
    assert length(names) == 15

    fetch!(conn, base(file, "paced-session") <> "/v/0.m4s")

    made = fn ->
      File.ls!(Path.join([Cinema.Paths.cache_dir(), "hls", "paced-session", "v"]))
      |> Enum.count(&String.ends_with?(&1, ".m4s"))
    end

    Process.sleep(1500)
    paused_at = made.()
    assert paused_at in 6..8, "made #{paused_at} segments while the player is at 0"

    for n <- 1..8, do: fetch!(conn, base(file, "paced-session") <> "/v/#{n}.m4s")
    Process.sleep(1500)
    assert made.() > paused_at
  end

  test "at most max_sessions play at once" do
    {:ok, _} = Cinema.Settings.update(%{"max_sessions" => "1"})
    file = import_clip("h264.mkv", "Heat.1995.mkv")

    {:ok, first} = Stream.session("session-one", file.id)
    {:ok, second} = Stream.session("session-two", file.id)
    refute Process.alive?(first)
    assert Process.alive?(second)
  end

  @tag :tmp_dir
  test "text tracks inside a video are extracted after import and offered", %{
    conn: conn,
    tmp_dir: dir
  } do
    srt = Path.join(dir, "inside.srt")
    File.write!(srt, "1\n00:00:03,000 --> 00:00:04,000\nInside\n")
    with_subs = Path.join(dir, "with-subs.mkv")

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-v error -y -i #{Path.expand("../../tmp/test/fixtures/h264.mkv", __DIR__)} -i #{srt} -map 0 -map 1 -c copy -c:s srt
           -metadata:s:s:0 language=spa -disposition:s:0 0) ++ [with_subs]
      )

    drop("Movies", [{"Heat.1995.mkv", ""}])
    File.cp!(with_subs, Path.join(Cinema.Libraries.inbox(library("Movies")), "Heat.1995.mkv"))
    %{status: "done"} = import!("Movies", "Heat.1995.mkv")
    file = Repo.one!(from f in MediaFile, where: f.role == "movie")

    assert_enqueued(worker: Cinema.Subtitles.Extract, args: %{file_id: file.id})
    assert :ok = perform_job(Cinema.Subtitles.Extract, %{file_id: file.id})

    Cinema.Settings.update(%{"subtitle_languages" => ["es"]})
    master = fetch!(conn, base(file, "inside-session") <> "/master.m3u8")
    assert master =~ ~s(NAME="Spanish",LANGUAGE="es",AUTOSELECT=YES,DEFAULT=YES)
    [_, track] = Regex.run(~r{URI="s/([^/]+)/index.m3u8"}, master)
    assert fetch!(conn, base(file, "inside-session") <> "/s/#{track}/subtitles.vtt") =~ "Inside"
  end

  test "unknown sessions and files are refused", %{conn: conn} do
    assert get(conn, "/stream/999/abcdefgh12/master.m3u8").status == 404
    assert get(conn, "/stream/1/x/master.m3u8").status == 404
  end

  test "a new session id each time" do
    assert Stream.new_id() != Stream.new_id()
    assert Stream.new_id() =~ ~r/^[A-Za-z0-9_-]{16}$/
  end
end
