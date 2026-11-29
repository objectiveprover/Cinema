defmodule Cinema.Import.Conflicts do
  @moduledoc """
  How each video of a release joins the other files of its episode (or
  movie), pure: the files the library already has for it, and the release's
  other videos of the same episode. An exact copy of a library file isn't
  settled here: that's a duplicate, asked about before.

  A video that meets another one is, by the user's choice (`manual`):

  * `"as" => "part"`: a part of the same video as `"of"` (a ref: `file:<id>`
    for a library version, `video:<path>` for a video of the release), at
    the place `"part"` (or after the others);
  * `"as" => "quality"`: another version, told apart by its resolution;
  * `"as" => "alternate"`: another version named `"edition"` ("Extended");
  * `"as" => "replace"`: instead of the library version `"of"`, which goes
    to the trash.

  Without a choice, the release's first video of an episode is the episode
  when the library has none; every other one waits for a choice. When every
  video of an episode is named as a part (CD1, pt2…) and the library has
  none, they're its parts in that order.
  """

  @typedoc """
  A video: its ref, the episodes (or movie) it holds, the part its name
  gives, the user's choice, and the refs of the library versions it meets.
  """
  @type video :: %{
          ref: String.t(),
          keys: [term],
          part: integer | nil,
          choice: map,
          library: [String.t()]
        }

  @typedoc """
  How a video goes in: whole; a part of the video whose first ref is
  `root` (the library version, or the release's video it was added to);
  another version; instead of a library version; or `{:conflict, refs}`,
  waiting for a choice, with the refs of the files it meets.
  """
  @type placement ::
          :whole
          | {:part, root :: String.t(), wanted :: integer | nil}
          | :quality
          | {:alternate, String.t()}
          | {:replace, String.t()}
          | {:conflict, [String.t()]}

  @doc "Settles the videos of a release (in path order): `%{ref => placement}`."
  @spec settle([video]) :: %{String.t() => placement}
  def settle(videos) do
    others = Map.new(videos, &{&1.ref, others(&1, videos)})

    chosen =
      for v <- videos, placement = chosen(v, others[v.ref]), into: %{}, do: {v.ref, placement}

    referenced = for {_, {:part, of, _}} <- chosen, into: MapSet.new(), do: of

    videos
    |> components()
    |> Enum.flat_map(&settle_component(&1, chosen, referenced, others))
    |> Map.new()
    |> roots()
  end

  @doc "The refs of the files `video` meets: the library's versions, then the release's videos."
  def others(video, videos),
    do: video.library ++ for(w <- videos, w.ref != video.ref, shares?(video, w), do: w.ref)

  defp shares?(a, b), do: Enum.any?(a.keys, &(&1 in b.keys))

  defp chosen(%{choice: choice}, others) do
    of = if choice["of"] in others, do: choice["of"], else: List.first(others)

    case {choice["as"], choice["edition"]} do
      {"part", _} when of != nil -> {:part, of, choice["part"]}
      {"quality", _} when others != [] -> :quality
      {"alternate", name} when is_binary(name) and name != "" -> {:alternate, name}
      {"replace", _} -> replace(choice["of"], others)
      _ -> nil
    end
  end

  defp replace(of, others) do
    library = Enum.filter(others, &String.starts_with?(&1, "file:"))
    target = if of in library, do: of, else: List.first(library)
    target && {:replace, target}
  end

  # Videos linked by the episodes they share.
  defp components(videos) do
    position = videos |> Enum.with_index() |> Map.new(fn {v, i} -> {v.ref, i} end)

    videos
    |> Enum.reduce([], fn v, groups ->
      {linked, apart} = Enum.split_with(groups, fn g -> Enum.any?(g, &shares?(&1, v)) end)
      [Enum.concat(linked) ++ [v] | apart]
    end)
    |> Enum.map(fn group -> Enum.sort_by(group, &position[&1.ref]) end)
  end

  defp settle_component(videos, chosen, referenced, others) do
    library? = Enum.any?(videos, &(&1.library != []))

    if not library? and auto_parts?(videos, chosen) do
      [root | _] = sorted = Enum.sort_by(videos, & &1.part)
      Enum.map(sorted, &{&1.ref, {:part, root.ref, &1.part}})
    else
      base =
        if not library?,
          do: Enum.find(videos, &(not Map.has_key?(chosen, &1.ref) and &1.ref not in referenced))

      Enum.map(videos, fn v ->
        cond do
          Map.has_key?(chosen, v.ref) -> {v.ref, chosen[v.ref]}
          v.ref in referenced -> {v.ref, {:part, v.ref, nil}}
          others[v.ref] == [] or v == base -> {v.ref, :whole}
          true -> {v.ref, {:conflict, others[v.ref]}}
        end
      end)
    end
  end

  defp auto_parts?([_, _ | _] = videos, chosen) do
    parts = Enum.map(videos, & &1.part)

    Enum.all?(parts, &is_integer/1) and Enum.uniq(parts) == parts and
      not Enum.any?(videos, &Map.has_key?(chosen, &1.ref))
  end

  defp auto_parts?(_videos, _chosen), do: false

  # A part of a part: of the first one.
  defp roots(placements) do
    Map.new(placements, fn
      {ref, {:part, of, wanted}} -> {ref, {:part, root(placements, of, MapSet.new()), wanted}}
      other -> other
    end)
  end

  defp root(placements, ref, seen) do
    case placements[ref] do
      {:part, of, _} when of != ref ->
        if MapSet.member?(seen, ref), do: ref, else: root(placements, of, MapSet.put(seen, ref))

      _ ->
        ref
    end
  end
end
