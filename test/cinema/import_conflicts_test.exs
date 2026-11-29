defmodule Cinema.Import.ConflictsTest do
  use ExUnit.Case, async: true

  alias Cinema.Import.{Conflicts, Parts}

  doctest Parts

  defp video(rel, keys, opts \\ []),
    do: %{
      ref: "video:" <> rel,
      keys: keys,
      part: opts[:part],
      choice: opts[:choice] || %{},
      library: opts[:library] || []
    }

  describe "parts are numbered" do
    test "in their order, the places asked for first" do
      members = for {ref, wanted} <- [a: nil, b: nil, c: 1], do: %{ref: ref, wanted: wanted}
      assert Parts.order(members) == %{c: 1, a: 2, b: 3}
    end

    test "a place asked for twice goes to the next free one; one too far is the last" do
      members = for {ref, wanted} <- [a: nil, b: 2, c: 2, d: 9], do: %{ref: ref, wanted: wanted}
      assert Parts.order(members) == %{b: 2, c: 3, d: 4, a: 1}
    end
  end

  describe "a release's videos of one episode" do
    test "the first is the episode; another waits for a choice" do
      assert Conflicts.settle([video("a", [1]), video("b", [1]), video("c", [2])]) == %{
               "video:a" => :whole,
               "video:b" => {:conflict, ["video:a"]},
               "video:c" => :whole
             }
    end

    test "named as distinct parts, they're its parts in that order" do
      assert Conflicts.settle([video("x", [1], part: 2), video("y", [1], part: 1)]) == %{
               "video:x" => {:part, "video:y", 2},
               "video:y" => {:part, "video:y", 1}
             }
    end

    test "named with the same part, they ask" do
      assert %{"video:y" => {:conflict, _}} =
               Conflicts.settle([video("x", [1], part: 1), video("y", [1], part: 1)])
    end

    test "a part of a part is a part of the first" do
      settled =
        Conflicts.settle([
          video("a", [1]),
          video("b", [1], choice: %{"as" => "part", "of" => "video:a"}),
          video("c", [1], choice: %{"as" => "part", "of" => "video:b", "part" => 1})
        ])

      assert settled == %{
               "video:a" => {:part, "video:a", nil},
               "video:b" => {:part, "video:a", nil},
               "video:c" => {:part, "video:a", 1}
             }
    end
  end

  describe "a video of an episode the library has" do
    test "always waits for a choice" do
      assert Conflicts.settle([video("a", [1], library: ["file:7"])]) == %{
               "video:a" => {:conflict, ["file:7"]}
             }
    end

    test "joins it as the user says" do
      library = ["file:7", "file:8"]

      settle = fn choice ->
        Conflicts.settle([video("a", [1], library: library, choice: choice)])["video:a"]
      end

      assert settle.(%{"as" => "part"}) == {:part, "file:7", nil}
      assert settle.(%{"as" => "part", "of" => "file:8", "part" => 1}) == {:part, "file:8", 1}
      assert settle.(%{"as" => "quality"}) == :quality
      assert settle.(%{"as" => "alternate", "edition" => "Uncut"}) == {:alternate, "Uncut"}
      assert settle.(%{"as" => "replace", "of" => "file:8"}) == {:replace, "file:8"}
      # An alternate without a name, or a file it doesn't meet, isn't a choice.
      assert {:conflict, _} = settle.(%{"as" => "alternate"})
      assert settle.(%{"as" => "part", "of" => "file:99"}) == {:part, "file:7", nil}
    end

    test "a choice without anything to meet is the episode itself" do
      assert Conflicts.settle([video("a", [1], choice: %{"as" => "quality"})]) == %{
               "video:a" => :whole
             }
    end
  end
end
