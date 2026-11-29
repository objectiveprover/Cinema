defmodule Cinema.ParseTest do
  use ExUnit.Case, async: true

  alias Cinema.Parse

  # {path inside the release, expected fields (others don't matter)}
  @movies [
    {"Heat (1995)/Heat (1995).mkv", title: "Heat", year: 1995},
    {"Heat.1995.1080p.BluRay.x264-GROUP.mkv", title: "Heat", year: 1995},
    {"The.Matrix.1999.REMASTERED.2160p.UHD.BluRay.x265.mkv", title: "The Matrix", year: 1999},
    {"Alien (1979) {tmdb-348}.mkv", title: "Alien", year: 1979, tmdb_id: 348},
    {"Heat (1995) [tmdbid-949]/movie.mkv", tmdb_id: 949},
    {"2001 A Space Odyssey (1968).mkv", title: "2001 A Space Odyssey", year: 1968},
    {"1917.2019.1080p.WEB-DL.mkv", title: "1917", year: 2019},
    {"1917.mkv", title: "1917", year: nil},
    {"Mr. Nobody (2009).mp4", title: "Mr. Nobody", year: 2009},
    {"Blade.Runner.2049.2017.2160p.mkv", title: "Blade Runner 2049", year: 2017},
    {"21 Jump Street (2012).mkv", title: "21 Jump Street", year: 2012, episodes: []},
    {"Amélie.2001.FRENCH.1080p.mkv", title: "Amélie", year: 2001},
    {"Leon.The.Professional.1994.Extended.mkv", title: "Leon The Professional", year: 1994},
    {"Kill.Bill.Vol.1.2003.mkv", title: "Kill Bill Vol 1", year: 2003},
    {"Some.Movie.2010.1080p/a7f9e2c1.mkv", title: "Some Movie", year: 2010},
    {"Some Movie (2010)/Some Movie CD1.avi", title: "Some Movie", year: 2010, part: 1},
    {"Some Movie (2010)/Some Movie - CD2.avi", part: 2},
    {"Some.Movie.2010.part1.mkv", title: "Some Movie", year: 2010, part: 1},
    # "Part 2" with a space is the title's, not a file's part.
    {"Harry.Potter.and.the.Deathly.Hallows.Part.2.2011.mkv",
     title: "Harry Potter and the Deathly Hallows Part 2", year: 2011, part: nil},
    {"Alien - 1979.mkv", title: "Alien", year: 1979, absolute: nil}
  ]

  @episodes [
    {"Breaking.Bad.S01E01.Pilot.720p.mkv", title: "Breaking Bad", season: 1, episodes: [1]},
    {"Breaking Bad (2008)/Season 01/Breaking Bad (2008) - S01E02 - Cat's in the Bag.mkv",
     title: "Breaking Bad", year: 2008, season: 1, episodes: [2]},
    {"Show.S02E03E04.mkv", season: 2, episodes: [3, 4]},
    {"Show.S02E03.pt2.mkv", season: 2, episodes: [3], part: 2},
    {"Show - S02E03 - Pt.1 - Title.mkv", season: 2, episodes: [3], part: 1},
    {"Show.S02E03-E05.mkv", season: 2, episodes: [3, 4, 5]},
    {"Show - S02E03-04 - Title.mkv", season: 2, episodes: [3, 4]},
    {"Show 1x05 Title.avi", title: "Show", season: 1, episodes: [5]},
    {"Dark (2017) {tmdb-70523}/Season 1/01.mkv",
     title: "Dark", year: 2017, tmdb_id: 70_523, season: 1, episodes: [1]},
    {"Dark/Season 2/03 - Ghosts.mkv", title: "Dark", season: 2, episodes: [3]},
    {"Dark/Season 2/03 Ghosts.mkv", title: "Dark", season: 2, episodes: [3]},
    {"Dark/Staffel 3/Episode 4.mkv", title: "Dark", season: 3, episodes: [4]},
    {"Doctor Who/Specials/Doctor.Who.S00E05.mkv", title: "Doctor Who", season: 0, episodes: [5]},
    {"Show/Specials/The Special One.mkv", title: "Show", season: 0, episodes: []},
    {"Kojak (1973)/Season 0/Movie - Kojak 1987 (The Price of Justice).mp4",
     title: "Kojak", year: 1973, season: 0, episodes: [], absolute: nil},
    {"S.W.A.T.2017.S01E01.1080p.mkv", title: "S W A T", year: 2017, season: 1, episodes: [1]},
    {"The.Office.US.S05E01.mkv", title: "The Office US", season: 5, episodes: [1]}
  ]

  @packs [
    {"The.Wire.Complete.Series.1080p/The.Wire.S01.1080p/Disc 1/The.Wire.S01E01.mkv",
     title: "The Wire", season: 1, episodes: [1]},
    {"The Wire Complete/Season 3/Disc 2/S03E07.mkv", title: "The Wire", season: 3, episodes: [7]},
    {"The.Wire.S01-S05.1080p/S01/E02.mkv", title: "The Wire", season: 1, episodes: [2]},
    {"Lost.Season.1-6.DVDRip/Lost Season 4/Lost - 4x05 - The Constant.avi",
     title: "Lost", season: 4, episodes: [5]},
    {"Some Show/Some.Show.S02.720p/some.show.s02e09.mkv",
     title: "some show", season: 2, episodes: [9]},
    # A range of years is when the show began.
    {"Creepshow 2019-2023 [S01-04]/S01/Creepshow_S01E01 [1080p.WEB-DL.H265-FT] [ENG-Lektor PL] [Alusia].mkv",
     title: "Creepshow", year: 2019, season: 1, episodes: [1]},
    {"Dark (2017–2020)/Season 2/Dark.S02E03.mkv", title: "Dark", year: 2017, season: 2},
    {"The.Wire.2002-2008.S03E01.mkv", title: "The Wire", year: 2002, season: 3}
  ]

  @anime [
    {"[SubsPlease] Jujutsu Kaisen - 37 (1080p) [ABCD1234].mkv",
     title: "Jujutsu Kaisen", absolute: 37, season: nil, episodes: []},
    {"[Group] One Piece - 1071v2 [1080p].mkv", title: "One Piece", absolute: 1071},
    {"Cowboy Bebop/Cowboy Bebop - 05.mkv", title: "Cowboy Bebop", absolute: 5},
    {"Cowboy Bebop/05.mkv", title: "Cowboy Bebop", absolute: 5}
  ]

  @extras [
    {"Heat (1995)/Featurettes/Making Of.mkv", extra_kind: "featurette", title: "Heat"},
    {"Heat (1995)/Behind The Scenes/Stunts.mkv", extra_kind: "behind_the_scenes"},
    {"Heat (1995)/Heat-trailer.mkv", extra_kind: "trailer"},
    {"Heat.1995.1080p/Sample/heat.sample.mkv", extra_kind: "sample"},
    {"Heat.1995.1080p/sample.mkv", extra_kind: "sample"},
    {"Show/Season 1/Extras/Bloopers.mkv", extra_kind: "other", season: 1},
    {"Heat (1995)/Heat.mkv", extra_kind: nil}
  ]

  for {group, cases} <- [
        movies: @movies,
        episodes: @episodes,
        packs: @packs,
        anime: @anime,
        extras: @extras
      ],
      {path, expected} <- cases do
    @path path
    @expected expected
    test "#{group}: #{path}" do
      guess = Parse.guess(Path.split(@path))

      for {field, value} <- @expected do
        assert {field, Map.fetch!(guess, field)} == {field, value}
      end
    end
  end

  test "video and subtitle extensions" do
    assert Parse.video?("a.MKV")
    refute Parse.video?("a.nfo")
    assert Parse.subtitle?("a.en.srt")
  end

  # {file name, title it belongs to, clean extra title}
  @extra_titles [
    {"The IT Crowd Extras 1 - Series 1 DVD-RIP x264 S4L.mkv", "The IT Crowd",
     "Extras 1 - Series 1"},
    {"Beyond the Book - Season Two.mkv", "The Leftovers", "Beyond the Book - Season Two"},
    {"Heat.1995.Behind.The.Scenes.1080p.BluRay.mkv", "Heat", "Behind The Scenes"},
    {"Making Of.mkv", "Heat", "Making Of"},
    {"[Grp] Interview with the cast [ABCD1234].mkv", "Dark", "Interview with the cast"},
    {"The.IT.Crowd.mkv", "The IT Crowd", "The IT Crowd"},
    {"1080p.mkv", "Heat", "1080p"}
  ]

  test "a file's own name" do
    assert Parse.own_name("Kojak (1973)/Season 0/Movie - Kojak 1987 (The Price of Justice).mp4") ==
             "Movie - Kojak 1987 (The Price of Justice)"

    assert Parse.own_name("Kojak.The.Price.of.Justice.1987.1080p.WEB-DL.mkv") ==
             "Kojak The Price of Justice 1987"

    assert Parse.own_name("1080p.mkv") == "1080p"
  end

  for {name, owner, expected} <- @extra_titles do
    @name name
    @owner owner
    @expected expected
    test "extra title: #{name}" do
      assert Parse.extra_title(@name, @owner) == @expected
    end
  end

  describe "a title stored inside a file" do
    test "is read like a file name, keeping its dots" do
      assert %{title: "Kojak", season: 1, episodes: [2]} =
               Parse.guess_text("Kojak - S01E02 - Close Cover")

      assert %{title: "Mr. Robot", year: 2015} = Parse.guess_text("Mr. Robot (2015)")
      assert Parse.own_name_text("Mr. Robot 1080p") == "Mr. Robot"
      assert Parse.own_name_text("1080p") == "1080p"
    end

    test "names an extra when it leaves something, else the file name does" do
      assert Parse.extra_title("Extras/t01.mkv", "Heat", "Heat - Making Of") == "Making Of"
      assert Parse.extra_title("Extras/Making Of.mkv", "Heat", "Heat") == "Making Of"
      assert Parse.extra_title("Extras/Making Of.mkv", "Heat", nil) == "Making Of"
    end
  end
end
