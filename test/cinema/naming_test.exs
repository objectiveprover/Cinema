defmodule Cinema.NamingTest do
  use ExUnit.Case, async: true

  alias Cinema.Naming

  test "sanitize makes names safe on any filesystem" do
    assert Naming.sanitize("Mission: Impossible") == "Mission - Impossible"
    assert Naming.sanitize("AC/DC: Live") == "AC-DC - Live"
    assert Naming.sanitize(~s(What? "Now" <here>*)) == "What Now here"
    assert Naming.sanitize("  Trailing dots...  ") == "Trailing dots"
  end

  test "display title: original if Latin script, else the English title" do
    assert Naming.display_title("Amélie", "Amelie") == "Amélie"
    assert Naming.display_title("千と千尋の神隠し", "Spirited Away") == "Spirited Away"
    assert Naming.display_title(nil, "Heat") == "Heat"
  end

  test "movie and title folder names" do
    assert Naming.title_dir("Heat", 1995, 949) == "Heat (1995) {tmdb-949}"
    assert Naming.movie_file("Heat", 1995, ".mkv") == "Heat (1995).mkv"
    assert Naming.movie_file("Heat", 1995, ".mkv", label: "2160p") == "Heat (1995) - 2160p.mkv"
    assert Naming.movie_file("Heat", 1995, ".avi", part: 2) == "Heat (1995) - part2.avi"
  end

  test "episode names" do
    assert Naming.episode_file("Dark", 2017, 1, [{1, "Secrets"}], ".mkv") ==
             "Dark (2017) - S01E01 - Secrets.mkv"

    assert Naming.episode_file("Dark", 2017, 1, [{1, "Secrets"}], ".mkv", part: 2) ==
             "Dark (2017) - S01E01 - Secrets - part2.mkv"

    assert Naming.episode_file("Dark", 2017, 1, [{1, nil}], ".mkv", label: "Uncut", part: 1) ==
             "Dark (2017) - S01E01 - Uncut - part1.mkv"

    assert Naming.episode_file("Dark", 2017, 1, [{2, "A"}, {3, "B"}], ".mkv") ==
             "Dark (2017) - S01E02-E03 - A & B.mkv"

    assert Naming.episode_file("Dark", 2017, 1, [{5, "Episode 5"}], ".mkv") ==
             "Dark (2017) - S01E05.mkv"

    assert Naming.episode_file("Dark", 2017, 1, [{5, "Ghosts: Part 1"}], ".mkv") ==
             "Dark (2017) - S01E05 - Ghosts - Part 1.mkv"
  end

  test "long names are cut to fit the filesystem" do
    name = Naming.episode_file("Show", 2020, 1, [{1, String.duplicate("é", 300)}], ".mkv")
    assert byte_size(name) <= 255

    assert String.ends_with?(name, ".mkv") and
             String.starts_with?(name, "Show (2020) - S01E01 - é")

    assert String.valid?(name)
  end

  test "subtitle names" do
    assert Naming.subtitle_file("Heat (1995)", ".srt", language: "en") == "Heat (1995).en.srt"

    assert Naming.subtitle_file("Heat (1995)", ".srt", language: "en", sdh: true, n: 2) ==
             "Heat (1995).en.sdh.2.srt"

    assert Naming.subtitle_file("Heat (1995)", ".srt", language: nil, forced: true) ==
             "Heat (1995).forced.srt"
  end
end
