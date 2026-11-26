defmodule Cinema.OpenSubtitlesTest do
  use Cinema.DataCase

  import Cinema.LibraryFixtures
  import Plug.Conn
  alias Cinema.OpenSubtitles
  alias Cinema.Catalog.{MediaFile, SubtitleFile}

  setup_all do
    ensure_clips()
  end

  setup do
    fresh_media()
    test = self()

    Req.Test.stub(Cinema.Metadata.OpenSubtitles, fn conn ->
      conn = fetch_query_params(conn)
      send(test, {:opensubtitles, conn.method, conn.request_path})
      reply(conn, conn.method, conn.request_path)
    end)

    imported!("Movies", "Alien.1979.1080p.BluRay-GRP.mkv")
    %{video: Repo.one!(from f in MediaFile, where: f.role == "movie")}
  end

  defp reply(conn, "GET", "/api/v1/subtitles") do
    hash = conn.query_params["moviehash"]

    data = [
      sub(1, "en", "Alien.1979.720p.WEB", false, 900),
      sub(2, "en", "Alien.1979.1080p.BluRay-GRP", false, 100),
      sub(3, "en", "Something.Else", true, 5),
      sub(4, "es", "Alien.1979.1080p.BluRay-GRP", false, 50)
    ]

    json(conn, %{"data" => data, "hash" => hash, "tmdb" => conn.query_params["tmdb_id"]})
  end

  defp reply(conn, "POST", "/api/v1/login"), do: json(conn, %{"token" => "t0k3n"})

  defp reply(conn, "POST", "/api/v1/download") do
    {:ok, body, conn} = read_body(conn)
    id = JSON.decode!(body)["file_id"]
    json(conn, %{"link" => "https://dl.example/file/#{id}", "remaining" => 19})
  end

  defp reply(conn, "GET", "/file/" <> id),
    do: send_resp(conn, 200, "1\n00:00:01,000 --> 00:00:02,000\nSubtitle #{id}\n")

  defp sub(id, lang, release, hash_match, downloads) do
    %{
      "attributes" => %{
        "language" => lang,
        "release" => release,
        "moviehash_match" => hash_match,
        "download_count" => downloads,
        "hearing_impaired" => false,
        "foreign_parts_only" => false,
        "files" => [%{"file_id" => id, "file_name" => release <> ".srt"}]
      }
    }
  end

  defp json(conn, body),
    do: conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(body))

  defp requests do
    receive do
      {:opensubtitles, method, path} -> [{method, path} | requests()]
    after
      0 -> []
    end
  end

  @tag :tmp_dir
  test "the hash is the size plus the 64-bit words of the first and last 64 KiB", %{tmp_dir: dir} do
    path = Path.join(dir, "data.bin")
    bytes = :crypto.strong_rand_bytes(200_000)
    File.write!(path, bytes)

    words = fn bin -> for <<w::little-64 <- bin>>, do: w end

    expected =
      Enum.sum([
        200_000
        | words.(binary_part(bytes, 0, 65_536)) ++
            words.(binary_part(bytes, 200_000 - 65_536, 65_536))
      ])

    expected =
      expected
      |> rem(18_446_744_073_709_551_616)
      |> Integer.to_string(16)
      |> String.downcase()
      |> String.pad_leading(16, "0")

    assert OpenSubtitles.moviehash(path) == expected
  end

  test "results: made for this file first, then the closest release name, then the most downloaded",
       %{video: file} do
    assert {:ok, results} = OpenSubtitles.search(file, ["en", "es"])
    assert Enum.map(results, & &1.file_id) == [3, 2, 4, 1]
    assert [{"GET", "/api/v1/subtitles"}] = requests()

    # A search made before comes from the store, unless asked again.
    assert {:ok, ^results} = OpenSubtitles.search(file, ["es", "en"])
    assert requests() == []
    assert {:ok, _} = OpenSubtitles.search(file, ["en", "es"], force: true)
    assert [_] = requests()
  end

  test "a download is saved next to the video, and only downloaded once", %{video: file} do
    {:ok, results} = OpenSubtitles.search(file, ["es"])
    _ = requests()
    spanish = Enum.find(results, &(&1.file_id == 4))

    assert {:ok, %SubtitleFile{path: path, language: "es", source: "opensubtitles"}} =
             OpenSubtitles.download(file, spanish)

    assert path == "Alien (1979) {tmdb-348}/Alien (1979).es.srt"
    assert File.read!(Path.join(Cinema.Libraries.dir(library("Movies")), path)) =~ "Subtitle 4"

    assert [{"POST", "/api/v1/login"}, {"POST", "/api/v1/download"}, {"GET", "/file/4"}] =
             requests()

    assert {:ok, %SubtitleFile{path: "Alien (1979) {tmdb-348}/Alien (1979).es.2.srt"}} =
             OpenSubtitles.download(file, spanish)

    assert requests() == []
    assert Enum.any?(Cinema.Subtitles.tracks(file), &(&1.language == "es"))
  end
end
