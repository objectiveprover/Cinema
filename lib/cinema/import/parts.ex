defmodule Cinema.Import.Parts do
  @moduledoc """
  Numbers the parts of a video split over several files (pure).
  """

  @doc """
  The part number of every member of one video: `members` are
  `%{ref, wanted}` in their natural order (the library's parts by number,
  then the release's files by path), `wanted` the place the user asked for
  (or nil). Returns `%{ref => n}`, numbered 1..length with no gaps.

  Wanted places are filled first (a place asked for twice goes to the next
  free one); everyone else keeps their order in the places left.

      iex> Cinema.Import.Parts.order([%{ref: "a", wanted: nil}, %{ref: "b", wanted: 1}])
      %{"a" => 2, "b" => 1}
  """
  def order(members) do
    count = length(members)
    {asked, rest} = Enum.split_with(members, &is_integer(&1.wanted))

    {placed, free} =
      Enum.reduce(asked, {%{}, Enum.to_list(1..count//1)}, fn m, {placed, free} ->
        slot = Enum.find(free, List.last(free), &(&1 >= min(max(m.wanted, 1), count)))
        {Map.put(placed, m.ref, slot), List.delete(free, slot)}
      end)

    rest
    |> Enum.zip(free)
    |> Map.new(fn {m, slot} -> {m.ref, slot} end)
    |> Map.merge(placed)
  end
end
