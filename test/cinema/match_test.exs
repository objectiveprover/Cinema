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

  test "absolute numbers count through the regular seasons" do
    order = Match.regular_order([{2, 1}, {2, 2}, {0, 1}, {1, 2}, {1, 1}, {2, 3}])
    assert Match.absolute_to_episode(1, order) == {1, 1}
    assert Match.absolute_to_episode(3, order) == {2, 1}
    assert Match.absolute_to_episode(5, order) == {2, 3}
    assert Match.absolute_to_episode(6, order) == nil
    assert Match.absolute_to_episode(0, order) == nil
  end

  test "candidate from a search result" do
    assert %Candidate{tmdb_id: 1, title: "Dark", year: 2017} =
             Match.candidate(%{"id" => 1, "name" => "Dark", "first_air_date" => "2017-12-01"})
  end
end
