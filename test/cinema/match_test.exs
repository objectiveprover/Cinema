defmodule Cinema.MatchTest do
  use ExUnit.Case, async: true

  alias Cinema.Match
  alias Cinema.Match.Candidate

  defp c(id, title, year, opts \\ []),
    do: %Candidate{
      tmdb_id: id,
      title: title,
      original_title: opts[:original],
      year: year,
      popularity: opts[:pop] || 1.0
    }

  describe "similarity" do
    test "ignores case, accents, punctuation and a leading article" do
      assert Match.similarity("The Matrix", "matrix") == 1.0
      assert Match.similarity("Amélie", "Amelie") == 1.0
      assert Match.similarity("S.W.A.T.", "S W A T") == 1.0
      assert Match.similarity("Law & Order", "Law and Order") == 1.0
      assert Match.similarity("Ocean's Eleven", "Oceans Eleven") == 1.0
    end

    test "is low for different titles" do
      assert Match.similarity("Heat", "Alien") < 0.5
    end
  end

  describe "assess" do
    test "accepts an exact title with the right year" do
      ranked =
        Match.rank(
          [c(949, "Heat", 1995), c(1, "Heat", 1972), c(2, "The Heat", 2013)],
          "Heat",
          1995
        )

      assert {:confident, %{tmdb_id: 949}} = Match.assess(ranked, 1995)
    end

    test "accepts the original title" do
      ranked =
        Match.rank(
          [c(194, "Amélie", 2001, original: "Le Fabuleux Destin d'Amélie Poulain")],
          "Le Fabuleux Destin d Amelie Poulain",
          2001
        )

      assert {:confident, %{tmdb_id: 194}} = Match.assess(ranked, 2001)
    end

    test "doesn't choose between two titles that are equally likely" do
      ranked = Match.rank([c(1, "Heat", 1995), c(2, "Heat", 1972)], "Heat", nil)
      assert {:ambiguous, [_, _]} = Match.assess(ranked, nil)
    end

    test "rejects a match whose year is far off" do
      ranked = Match.rank([c(1, "Dune", 1984)], "Dune", 2021)
      assert {:ambiguous, _} = Match.assess(ranked, 2021)
    end

    test "rejects a weak title match" do
      ranked = Match.rank([c(1, "The Heat Is On", 1995)], "Heat", 1995)
      assert {:ambiguous, _} = Match.assess(ranked, 1995)
    end

    test "nothing found" do
      assert {:ambiguous, []} = Match.assess([], 1995)
    end
  end

  describe "rank_search" do
    defp terror_candidates do
      [
        {75_191, "The Terror"},
        {245_703, "The Terror: Devil in Silver"},
        {1, "Terror"},
        {2, "Terror Tract"},
        {3, "Terror Train"},
        {4, "Terror Lake"},
        {5, "Night Terror"},
        {6, "Terror Bay"},
        {7, "Terror Isle"},
        {8, "Terror Hunt"},
        {9, "Terror Zone"}
      ]
      |> Enum.map(fn {id, name} ->
        %Match.Candidate{tmdb_id: id, title: name, original_title: name}
      end)
    end

    test "a title starting with what was typed comes right after exact ones" do
      ids = terror_candidates() |> Match.rank_search("the terror", nil) |> Enum.map(& &1.tmdb_id)
      assert Enum.take(ids, 3) |> Enum.sort() == [1, 75_191, 245_703]

      # The plain ranking (matching by name alone) leaves it out of the first 8.
      plain = terror_candidates() |> Match.rank("the terror", nil) |> Enum.map(& &1.tmdb_id)
      refute 245_703 in Enum.take(plain, 8)
    end

    test "words in the middle of a title count too, but not parts of words" do
      ranked =
        [
          %Match.Candidate{tmdb_id: 1, title: "Night Terror"},
          %Match.Candidate{tmdb_id: 2, title: "Terrorists"}
        ]
        |> Match.rank_search("terror", nil)

      assert hd(ranked).tmdb_id == 1
    end
  end

  test "absolute numbers count through the regular seasons" do
    order = Match.regular_order([{2, 1}, {2, 2}, {0, 1}, {1, 2}, {1, 1}, {2, 3}])
    assert Match.absolute_to_episode(1, order) == {1, 1}
    assert Match.absolute_to_episode(3, order) == {2, 1}
    assert Match.absolute_to_episode(5, order) == {2, 3}
    assert Match.absolute_to_episode(6, order) == nil
    assert Match.absolute_to_episode(0, order) == nil
  end

  describe "episode by name" do
    defp ep(number, name, year \\ 1990),
      do: %{episode_number: number, name: name, air_date: Date.new!(year, 1, 1)}

    defp specials,
      do: [
        ep(1, "Kojak: The Belarus File", 1985),
        ep(2, "Kojak: The Price of Justice", 1987),
        ep(3, "Kojak: Ariana", 1989)
      ]

    defp by_name(name, episodes \\ specials(), shows \\ ["Kojak"]) do
      case Match.episode_by_name(name, episodes, shows) do
        {:ok, episode} -> episode.episode_number
        {:ambiguous, tied} -> {:ambiguous, Enum.map(tied, & &1.episode_number)}
        :none -> :none
      end
    end

    test "a TV movie named after the show, with or without the show and year" do
      assert by_name("Movie - Kojak 1987 (The Price of Justice)") == 2
      assert by_name("Kojak - The Price of Justice (1987)") == 2
      assert by_name("The Price of Justice") == 2
      assert by_name("Price of Justice") == 2
      assert by_name("Movie - Kojak 1989 (Ariana)") == 3
    end

    test "an episode named without the show" do
      episodes = [ep(1, "The Price of Justice"), ep(2, "Ariana")]
      assert by_name("Movie - Kojak 1987 (The Price of Justice)", episodes) == 1
      assert by_name("Ariana", episodes) == 2
    end

    test "a short name counts only when it's all the name says" do
      assert by_name("Kojak - Ariana (Uncut Version)") == :none
      assert by_name("Ariana") == 3
    end

    test "the show's name alone only matches itself" do
      episodes = [ep(1, "Doctor Who", 1996), ep(2, "The Day of the Doctor", 2013)]
      shows = ["Doctor Who"]
      assert by_name("Doctor Who - Some Other Special", episodes, shows) == :none
      assert by_name("Doctor Who (1996)", episodes, shows) == 1

      assert by_name("Doctor Who - The Day of the Doctor - 50th Anniversary", episodes, shows) ==
               2
    end

    test "a name in the show's name is still found" do
      episodes = [ep(1, "The Price of Justice")]
      assert by_name("The Price of Justice", episodes, ["Justice"]) == 1
      assert by_name("Justice - The Price of Justice", episodes, ["Justice"]) == 1
    end

    test "the longest name held wins, and the year settles a tie" do
      episodes = [ep(1, "Christmas Special", 2005), ep(2, "Christmas Special", 2006)]
      assert by_name("Show - Christmas Special 2006", episodes, ["Show"]) == 2
      assert by_name("Show - Christmas Special", episodes, ["Show"]) == {:ambiguous, [1, 2]}

      episodes = [ep(1, "Of Justice"), ep(2, "The Price of Justice")]
      assert by_name("Kojak - The Price of Justice - Extended Cut", episodes) == 2
    end

    test "nothing alike" do
      assert by_name("a7f9e2c1") == :none
      assert by_name("Ariana", [ep(1, nil)]) == :none
    end
  end

  test "candidate from a search result" do
    assert %Candidate{tmdb_id: 1, title: "Dark", year: 2017} =
             Match.candidate(%{"id" => 1, "name" => "Dark", "first_air_date" => "2017-12-01"})
  end
end
