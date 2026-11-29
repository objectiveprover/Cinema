defmodule Cinema.Match do
  @moduledoc """
  Ranks search results against what a file name says (pure).

  A candidate scores on how close its title (or original title) is to the
  guessed title, and on its year. The best one is accepted on its own only
  when it's clearly right: the title matches almost exactly, the year agrees
  when the name had one, and no other candidate comes close. Anything else
  is left for the user to choose.
  """

  defmodule Candidate do
    @moduledoc "A search result, reduced to what ranking and the UI need."
    @derive JSON.Encoder
    defstruct [
      :tmdb_id,
      :title,
      :original_title,
      :year,
      :overview,
      :poster_path,
      popularity: 0.0,
      score: 0.0
    ]
  end

  @accept 0.9
  @margin 0.08

  @doc "A candidate from a TMDB movie or TV search result."
  def candidate(%{"id" => id} = result) do
    date = result["release_date"] || result["first_air_date"]

    %Candidate{
      tmdb_id: id,
      title: result["title"] || result["name"],
      original_title: result["original_title"] || result["original_name"],
      year: year(date),
      overview: result["overview"],
      poster_path: result["poster_path"],
      popularity: result["popularity"] || 0.0
    }
  end

  defp year(<<y::binary-size(4), _::binary>>) do
    case Integer.parse(y) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp year(_), do: nil

  @doc "Candidates scored against `title` and `year`, best first."
  def rank(candidates, title, year), do: rank_by(candidates, title, year, &similarity/2)

  @doc """
  Candidates scored against what the user typed, best first. Like `rank/3`,
  but a title that starts with the words typed ("The Terror: Devil in
  Silver" for "the terror") or contains them ranks close to an exact one,
  so a search for a show finds its spin-offs and separately listed
  seasons. Matching by name alone keeps `rank/3`.
  """
  def rank_search(candidates, query, year),
    do: rank_by(candidates, query, year, &max(similarity(&1, &2), containment(&1, &2)))

  defp rank_by(candidates, title, year, alike) do
    candidates
    |> Enum.map(&%{&1 | score: score(&1, title, year, alike)})
    |> Enum.sort_by(&{-&1.score, -&1.popularity})
  end

  defp score(c, title, year, alike) do
    name =
      [c.title, c.original_title]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&alike.(&1, title))
      |> Enum.max(fn -> 0.0 end)

    name * 0.8 + year_score(c.year, year)
  end

  # How well `title` holds the whole of `query`, as words. Starting with
  # exactly what was typed, article and all, counts most: "The Terror: …"
  # comes before "Terror Train" for "the terror".
  defp containment(title, query) do
    {t, q} = {normalize(title), normalize(query)}
    {tw, qw} = {words(title), words(query)}

    cond do
      q == "" -> 0.0
      String.starts_with?(tw <> " ", qw <> " ") -> 0.95
      String.starts_with?(t <> " ", q <> " ") -> 0.9
      String.contains?(" " <> t <> " ", " " <> q <> " ") -> 0.85
      true -> 0.0
    end
  end

  defp year_score(_, nil), do: 0.15
  defp year_score(nil, _), do: 0.0
  defp year_score(y, y), do: 0.2
  defp year_score(a, b) when abs(a - b) == 1, do: 0.12
  defp year_score(_, _), do: 0.0

  @doc """
  `{:confident, candidate}` when the top of a ranked list is clearly the
  title, otherwise `{:ambiguous, ranked}`.
  """
  def assess([], _year), do: {:ambiguous, []}

  def assess([top | rest] = ranked, year) do
    close_second? = match?([second | _] when top.score - second.score < @margin, rest)
    year_ok? = year == nil or (top.year != nil and abs(top.year - year) <= 1)

    if top.score >= @accept and year_ok? and not close_second?,
      do: {:confident, top},
      else: {:ambiguous, ranked}
  end

  @doc """
  How alike two titles are, from 0 to 1, after normalizing both (case,
  accents, punctuation, a leading article, spaced-out initials).
  """
  def similarity(a, b) do
    {a, b} = {normalize(a), normalize(b)}

    cond do
      a == b -> 1.0
      a == "" or b == "" -> 0.0
      sorted_words(a) == sorted_words(b) -> 0.95
      true -> 1 - levenshtein(a, b) / max(String.length(a), String.length(b))
    end
  end

  defp sorted_words(s), do: s |> String.split() |> Enum.sort()

  @doc "Lowercase, no accents or punctuation, `&` as `and`, no leading article."
  def normalize(nil), do: ""

  def normalize(text), do: text |> words() |> String.replace(~r/^(the|a|an) /, "")

  # `normalize/1` keeping a leading article.
  defp words(nil), do: ""

  defp words(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace("&", " and ")
    |> String.replace(~r/['’]/u, "")
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> join_initials()
    |> String.trim()
  end

  # "s w a t" and "S.W.A.T." both become "swat".
  defp join_initials(text) do
    Regex.replace(~r/\b(?:\p{L} ){1,}\p{L}\b/u, text, &String.replace(&1, " ", ""))
  end

  defp levenshtein(a, b) do
    b = String.graphemes(b)

    a
    |> String.graphemes()
    |> Enum.reduce(Enum.to_list(0..length(b)), fn ca, [prev_first | _] = prev ->
      prev
      |> Enum.zip(tl(prev))
      |> Enum.zip(b)
      |> Enum.reduce({[prev_first + 1], prev_first + 1}, fn {{diag, up}, cb}, {row, left} ->
        cost = if ca == cb, do: 0, else: 1
        value = min(min(left + 1, up + 1), diag + cost)
        {[value | row], value}
      end)
      |> elem(0)
      |> Enum.reverse()
    end)
    |> List.last()
  end

  @doc """
  The `{season, episode}` with an absolute number, counting through
  `order`: the episodes in broadcast order (see `regular_order/1`, or an
  "absolute" episode group).
  """
  def absolute_to_episode(absolute, order) when absolute >= 1, do: Enum.at(order, absolute - 1)
  def absolute_to_episode(_absolute, _order), do: nil

  @doc "Regular seasons' episodes (`{season, episode}`, season ≥ 1) in order."
  def regular_order(episodes),
    do: episodes |> Enum.filter(fn {s, _} -> s >= 1 end) |> Enum.sort()

  # ---- Episodes by name ---------------------------------------------------

  # Words that say what kind of video it is, not which one.
  @kind_words ~w(movie film telefilm)

  @doc """
  The episode a video without an episode number is, found by name: the one
  of `episodes` (each with `:name` and `:air_date`) that `name`, what the
  file calls the video, calls by its name. Both are read as words, without
  years, words for the kind of video ("movie") and the show's name
  (`show_names`) in front, so "Movie - Kojak 1987 (The Price of Justice)"
  is the special "Kojak: The Price of Justice".

  An episode's name matches when it's all the video's name says, or when
  the video's name holds it and it has two words or more beyond the show's
  name (one word, or the show's name alone, would match too much). A whole
  name beats a held one and a longer name a shorter one; a tie goes to the
  episode that aired in a year the name gives.

  Returns `{:ok, episode}`, `{:ambiguous, episodes}` or `:none`.
  """
  def episode_by_name(name, episodes, show_names) do
    shows = show_names |> Enum.map(&words/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()
    text = words(name)
    years = for w <- String.split(text), year?(w), do: String.to_integer(w)

    said =
      [text, drop_show(text, shows, :anywhere)]
      |> Enum.map(&own_words/1)
      |> Enum.reject(&(&1 == []))
      |> Enum.uniq()

    episodes
    |> Enum.flat_map(&List.wrap(name_match(&1, said, shows)))
    |> best_by_name(years)
  end

  defp name_match(episode, said, shows) do
    full = episode.name |> words() |> own_words()
    own = episode.name |> words() |> drop_show(shows, :prefix) |> own_words()

    cond do
      full != [] and (full in said or own in said) -> {episode, {1, length(full)}}
      length(own) >= 2 and Enum.any?(said, &holds?(&1, own)) -> {episode, {0, length(own)}}
      true -> nil
    end
  end

  defp best_by_name([], _years), do: :none

  defp best_by_name(matches, years) do
    top = matches |> Enum.map(&elem(&1, 1)) |> Enum.max()
    tied = for {episode, ^top} <- matches, do: episode

    case {tied, Enum.filter(tied, &(aired_year(&1) in years))} do
      {[episode], _} -> {:ok, episode}
      {_, [episode]} -> {:ok, episode}
      _ -> {:ambiguous, tied}
    end
  end

  defp aired_year(%{air_date: %Date{year: year}}), do: year
  defp aired_year(_), do: nil

  # The show's name, at the start (`:prefix`) or wherever it first is.
  defp drop_show(text, shows, where) do
    padded = " " <> text <> " "

    shows
    |> Enum.find(fn show ->
      if where == :prefix,
        do: String.starts_with?(padded, " " <> show <> " "),
        else: String.contains?(padded, " " <> show <> " ")
    end)
    |> case do
      nil -> text
      show -> padded |> String.replace(" " <> show <> " ", " ", global: false) |> String.trim()
    end
  end

  # The words that name the video, without years, kind words and a
  # leading article.
  defp own_words(text) do
    text
    |> String.split()
    |> Enum.reject(&(&1 in @kind_words or year?(&1)))
    |> case do
      [article | [_ | _] = rest] when article in ~w(the a an) -> rest
      list -> list
    end
  end

  defp year?(word), do: Regex.match?(~r/^(?:19|20)\d{2}$/, word)

  # Whether `part` is a run of `list`.
  defp holds?(list, part),
    do: list |> Enum.chunk_every(length(part), 1, :discard) |> Enum.member?(part)
end
