defmodule Cinema.Import.Run do
  @moduledoc """
  Imports one release from an inbox.

  1. Lists and classifies its files (`Cinema.Import.Release`), probes the
     videos and extras (the title stored inside a file helps match it and
     name an extra), and pairs every subtitle with a video or extra of the
     release.
  2. Matches every main video to a title; if any can't be matched, the whole
     release waits in the inbox for the user (`needs_match`). Videos the
     user marked as extras skip this and belong to the title they chose.
  3. Catalogues the titles (stored metadata first) and settles which episode
     each video is. An episode the stored data doesn't list makes Cinema ask
     TMDB again, once per title, before giving up.
  4. Waits for the user if a subtitle's video can't be told (subtitles are
     never thrown away).
  5. Looks for exact copies of library files; if there are some, the
     release waits for a decision (`duplicate`). Any other video of an
     episode (or movie) that already has a file, in the library or the
     release, waits for the user to say how it joins it: as a part, another
     version, or instead of it (`Cinema.Import.Conflicts`).
  6. Moves videos, subtitles and extras into the library, recording each
     file's original name, and sends everything else to the trash.

  A release with only subtitles adds them to files already in the library.

  Each file's row is written right after the file is moved, so the database
  matches the disk even if a run stops halfway; running again picks up
  whatever is still in the inbox.
  """
  require Logger
  import Ecto.Query

  alias Cinema.{Catalog, FS, Libraries, Naming, Parse, Probe, Repo}
  alias Cinema.Catalog.{Manage, MediaFile, Movie, SeasonSource, Show, Store, SubtitleFile}
  alias Cinema.Import.{Conflicts, Item, Kind, Parts, Release}

  @doc "Runs the import of `item`; returns the updated item."
  def run(%Item{} = item) do
    item = Repo.preload(item, :library, force: true)
    item = put_status(item, status: "processing", message: nil)
    ctx = context(item)

    outcome =
      try do
        process(ctx)
      rescue
        e ->
          Logger.error(
            "import of #{item.inbox_path} failed: " <> Exception.format(:error, e, __STACKTRACE__)
          )

          {:error,
           "Something went wrong (details are in the log): #{first_line(Exception.message(e))}"}
      end

    finish(item, outcome)
  end

  defp first_line(text), do: text |> String.split("\n", parts: 2) |> hd() |> String.slice(0, 200)

  defp context(item) do
    library = item.library
    inbox = Libraries.inbox(library)

    %{
      item: item,
      library: library,
      kind: Kind.for(library),
      inbox: inbox,
      root: Path.join(inbox, item.inbox_path),
      library_dir: Libraries.dir(library)
    }
  end

  defp process(ctx) do
    with :ok <- present(ctx) do
      parts = ctx.root |> Release.files(ctx.inbox) |> Release.classify()

      case parts do
        %{video: [_ | _]} ->
          import_videos(ctx, parts)

        %{extra: [], subtitle: [_ | _]} ->
          import_subtitles(ctx, parts)

        _ ->
          {:error, "There's no video here to import (extras alone aren't imported)."}
      end
    end
  end

  defp present(%{root: root}),
    do: if(File.exists?(root), do: :ok, else: {:gone, "It's no longer in the inbox."})

  defp import_videos(ctx, parts) do
    parts = probe_files(parts)

    {paired, ambiguous} =
      Release.pair_subtitles(
        parts.subtitle,
        targets(parts, ctx.item.manual),
        chosen_videos(ctx.item.manual)
      )

    result =
      with {:ok, matched} <- match_all(ctx, parts.video),
           {:ok, titles} <- catalogue_all(ctx, matched),
           {:ok, assigned} <- resolve_all(ctx, matched, titles),
           :ok <- subtitles_settled(ctx, assigned, ambiguous),
           {main, owned} = split_extras(assigned),
           {:ok, plan} <- check_existing(ctx, main) do
        apply_plan(ctx, parts, Map.merge(plan, %{owned: owned, subtitles: paired}), titles)
      end

    ask_about_subtitles(result, ambiguous)
  end

  # What a subtitle can belong to: the videos (main unless marked as an
  # extra) and the extras of the release, samples aside.
  defp targets(parts, manual) do
    Enum.map(parts.video, &Map.put(&1, :main?, not extra_choice?(manual[&1.rel]))) ++
      for(e <- parts.extra, e.extra_kind != "sample", do: Map.put(e, :main?, false))
  end

  defp extra_choice?(%{"extra" => kind, "tmdb_id" => _}) when is_binary(kind), do: true
  defp extra_choice?(_), do: false

  defp chosen_videos(manual),
    do: for({path, %{"video" => rel}} <- manual, into: %{}, do: {path, rel})

  # ---- Matching -----------------------------------------------------------

  defp match_all(ctx, videos) do
    results = Enum.map(videos, &{&1, match(ctx, &1, Map.get(ctx.item.manual, &1.rel, %{}))})

    case Enum.find(results, &match?({_, {:error, _}}, &1)) do
      {_, {:error, message}} ->
        {:error, message}

      nil ->
        if Enum.all?(results, &match?({_, {:ok, _}}, &1)),
          do: {:ok, Enum.map(results, fn {v, {:ok, m}} -> {v, m} end)},
          else:
            {:hold, "needs_match", Enum.map(results, &describe_match/1),
             "Some videos need to be matched by hand."}
    end
  end

  # A video marked as an extra belongs to the title chosen with it.
  defp match(_ctx, _video, %{"extra" => kind, "tmdb_id" => id} = manual) when is_binary(kind),
    do: {:ok, %{tmdb_id: id, extra: kind, title: manual["title"], season: manual["season"]}}

  # A video unmatched by hand waits to be matched by hand. One that kept its
  # show (and season) waits for its episode, once the others are resolved
  # (see `resolve/4`), so they're shown with theirs; else for its title.
  defp match(_ctx, _video, %{"unmatched" => true, "tmdb_id" => id} = manual)
       when not is_nil(id),
       do: {:ok, %{tmdb_id: id, season: manual["season"], unmatched_by_hand: true}}

  defp match(_ctx, _video, %{"unmatched" => true}),
    do: {:unmatched, %{reason: "Unmatched by hand. Pick its title.", candidates: []}}

  defp match(ctx, video, manual), do: ctx.kind.match(video, manual)

  defp describe_match({video, {:ok, match}}),
    do:
      file_info(video, %{
        "status" => "matched",
        "tmdb_id" => match.tmdb_id,
        "season" => match[:season]
      })

  defp describe_match({video, {:unmatched, %{reason: reason, candidates: candidates}}}),
    do:
      file_info(video, %{
        "status" => "unmatched",
        "reason" => reason,
        "candidates" => Enum.map(candidates, &Map.from_struct/1)
      })

  defp file_info(video, extra) do
    guess = video.guess

    Map.merge(
      %{
        "type" => "video",
        "path" => video.rel,
        "size" => video[:size],
        "guess" => guess_info(guess),
        "embedded_title" => embedded_title(video)
      },
      extra
    )
  end

  defp guess_info(guess),
    do: %{
      "title" => guess.title,
      "year" => guess.year,
      "season" => guess.season,
      "episodes" => guess.episodes,
      "absolute" => guess.absolute
    }

  defp catalogue_all(ctx, matched) do
    matched
    |> Enum.map(fn {_, m} -> m.tmdb_id end)
    |> Enum.uniq()
    |> Enum.reduce_while({:ok, %{}}, fn id, {:ok, acc} ->
      case ctx.kind.catalogue(ctx.library, id) do
        {:ok, title} -> {:cont, {:ok, Map.put(acc, id, title)}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  # Episodes the stored data doesn't list make Cinema ask TMDB again (once
  # per title, for just those seasons) and settle those videos again.
  defp resolve_all(ctx, matched, titles) do
    first = Enum.map(matched, fn {v, m} -> {v, m, resolve(ctx, v, m, titles)} end)

    missing =
      for {_, m, {:not_listed, season, _}} <- first, reduce: %{} do
        acc -> Map.update(acc, m.tmdb_id, [season], &Enum.uniq([season | &1]))
      end

    with {:ok, titles} <- refresh_titles(ctx, missing, titles) do
      first
      |> Enum.map(fn
        {v, m, {:not_listed, _, _}} -> {v, m, resolve(ctx, v, m, titles)}
        settled -> settled
      end)
      |> settled_or_hold(ctx)
    end
  end

  defp resolve(_ctx, _video, %{unmatched_by_hand: true}, _titles),
    do: {:unmatched, "Unmatched by hand. Pick its episode."}

  defp resolve(_ctx, video, %{extra: kind} = m, titles) do
    title = Map.fetch!(titles, m.tmdb_id)

    {:ok,
     Map.merge(owner_key(title), %{
       extra: kind,
       extra_title:
         m[:title] || Parse.extra_title(video.rel, title_name(title), embedded_title(video)),
       season: m[:season]
     })}
  end

  defp resolve(ctx, video, m, titles),
    do: ctx.kind.resolve(video, m, Map.fetch!(titles, m.tmdb_id))

  defp refresh_titles(_ctx, missing, titles) when missing == %{}, do: {:ok, titles}

  defp refresh_titles(ctx, missing, titles) do
    Enum.reduce_while(missing, {:ok, titles}, fn {id, seasons}, {:ok, acc} ->
      case ctx.kind.refresh_seasons(Map.fetch!(acc, id), Enum.sort(seasons)) do
        {:ok, title} -> {:cont, {:ok, Map.put(acc, id, title)}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp settled_or_hold(results, ctx) do
    if Enum.all?(results, &match?({_, _, {:ok, _}}, &1)) do
      {:ok, Enum.map(results, fn {v, _m, {:ok, a}} -> {v, a} end)}
    else
      infos =
        Enum.map(results, fn
          {v, _m, {:ok, a}} ->
            matched_info(ctx, v, a)

          {v, m, {:not_listed, season, reason}} ->
            file_info(v, %{
              "status" => "unmatched",
              "tmdb_id" => m.tmdb_id,
              "season" => season,
              "reason" => reason,
              "not_listed" => true
            })

          {v, m, {:unmatched, reason}} ->
            file_info(v, %{
              "status" => "unmatched",
              "tmdb_id" => m.tmdb_id,
              "season" => m[:season],
              "reason" => reason
            })
        end)

      {:hold, "needs_match", infos, "Some videos need to be matched by hand."}
    end
  end

  defp matched_info(ctx, video, a) do
    file_info(video, %{
      "status" => "matched",
      "tmdb_id" => title_of(a).tmdb_id,
      "match" => describe(ctx, a),
      "extra" => a[:extra],
      "season" => a[:season],
      "episodes" => episode_numbers(a),
      "episode_label" => episode_label(a),
      "label" => describe_probe(video[:probe])
    })
  end

  # "S03E01 · Pepper" for a video matched to episodes.
  defp episode_label(%{season: season, episodes: [first | _] = episodes}) do
    "S#{Naming.pad(season)}" <>
      Enum.map_join(episodes, &"E#{Naming.pad(&1.episode_number)}") <>
      if(first.name, do: " · " <> first.name, else: "")
  end

  defp episode_label(_a), do: nil

  defp describe(_ctx, %{extra: kind} = a) do
    season = if a[:show] && a.season, do: " · season #{a.season}", else: ""
    "#{title_name(title_of(a))} · #{Naming.extra_dir(kind)}: #{a.extra_title}#{season}"
  end

  defp describe(ctx, a), do: ctx.kind.describe(a)

  defp owner_key(%Movie{} = movie), do: %{movie: movie}
  defp owner_key(%Show{} = show), do: %{show: show}

  defp title_of(a), do: a[:movie] || a[:show]

  defp title_name(%Movie{title: title}), do: title
  defp title_name(%Show{name: name}), do: name

  defp split_extras(assigned) do
    {main, extras} = Enum.split_with(assigned, fn {_, a} -> !a[:extra] end)
    {main, Enum.map(extras, fn {v, a} -> Map.merge(v, %{extra_kind: a.extra, owner: a}) end)}
  end

  # ---- Subtitles without a known video ---------------------------------------

  defp subtitles_settled(_ctx, _assigned, []), do: :ok

  defp subtitles_settled(ctx, assigned, _ambiguous),
    do:
      {:hold, "needs_match", Enum.map(assigned, fn {v, a} -> matched_info(ctx, v, a) end),
       "Some subtitles need to be paired with a video."}

  # Unpaired subtitles are asked about along with whatever else the release
  # is waiting for.
  defp ask_about_subtitles({:hold, "needs_match", files, message}, [_ | _] = ambiguous),
    do: {:hold, "needs_match", files ++ Enum.map(ambiguous, &subtitle_row/1), message}

  defp ask_about_subtitles(result, _ambiguous), do: result

  defp subtitle_row({sub, suggestions}) do
    %{
      "type" => "subtitle",
      "path" => sub.rel,
      "status" => "unpaired",
      "language" => subtitle_language(sub),
      "reason" => "Which video is this subtitle for?",
      "suggestions" =>
        Enum.map(suggestions, fn %{target: t, reason: reason} ->
          %{"path" => t.rel, "label" => target_label(t), "reason" => reason}
        end)
    }
  end

  defp subtitle_language(sub),
    do: (sub.rel |> Path.basename() |> Path.rootname() |> Release.subtitle_info()).language

  defp target_label(%{main?: false, extra_kind: kind}), do: "Extra · #{Naming.extra_dir(kind)}"
  defp target_label(%{main?: false}), do: "Extra"

  defp target_label(%{guess: guess}) do
    case guess do
      %{season: s, episodes: [_ | _] = eps} when is_integer(s) ->
        "S#{Naming.pad(s)}" <> Enum.map_join(eps, &"E#{Naming.pad(&1)}")

      %{absolute: n} when is_integer(n) ->
        "Episode #{n}"

      %{title: title} when is_binary(title) ->
        Enum.join(Enum.reject([title, guess.year], &is_nil/1), " ")

      _ ->
        "Video"
    end
  end

  # Every video and extra once, before matching.
  defp probe_files(parts) do
    probed = fn files -> Enum.map(files, &Map.put(&1, :probe, probe(&1))) end
    %{parts | video: probed.(parts.video), extra: probed.(parts.extra)}
  end

  defp probe(file) do
    case Probe.run(file.abs) do
      {:ok, probe} ->
        probe

      {:error, reason} ->
        Logger.warning("can't probe #{file.rel}: #{reason}")
        nil
    end
  end

  @doc "The title stored inside a probed video, if any."
  def embedded_title(file), do: get_in(file, [:probe, :title])

  # ---- A release of subtitles alone --------------------------------------------

  # Each subtitle joins a file already in the library: the one picked by
  # hand, or the only file of the episode or movie its name points to.
  defp import_subtitles(ctx, parts) do
    results = Enum.map(parts.subtitle, &subtitle_owner(ctx, &1))

    cond do
      error = Enum.find(results, &match?({:error, _}, &1)) ->
        error

      Enum.all?(results, &match?({:ok, _, _}, &1)) ->
        Enum.reduce(results, MapSet.new(), fn {:ok, sub, file}, taken ->
          info =
            sub
            |> Map.fetch!(:rel)
            |> Path.basename()
            |> Path.rootname()
            |> Release.subtitle_info()

          place_subtitles(ctx, file, file.path, [{sub, file, info}], taken)
        end)

        Enum.each(parts.leftover, &FS.trash(&1.abs, ctx.inbox, trash_label(ctx)))
        clean_up(ctx)

        {:done,
         %{
           "titles" =>
             results
             |> Enum.map(fn {:ok, _sub, file} -> file_title(file) end)
             |> Enum.reject(&is_nil/1)
             |> Enum.map(&title_ref/1)
             |> Enum.uniq(),
           "videos" => 0,
           "subtitles" => length(results),
           "trashed" => length(parts.leftover)
         }}

      true ->
        rows =
          Enum.map(results, fn
            {:ok, sub, file} ->
              library_subtitle_row(sub, %{"status" => "matched", "match" => library_label(file)})

            {:ask, row} ->
              row
          end)

        {:hold, "needs_match", rows,
         "Some subtitles need to be matched with a video in the library."}
    end
  end

  defp subtitle_owner(ctx, sub) do
    manual = Map.get(ctx.item.manual, sub.rel, %{})

    case chosen_library_file(ctx, manual["file_id"]) do
      %MediaFile{} = file -> {:ok, sub, file}
      nil -> find_library_file(ctx, sub, manual)
    end
  end

  defp chosen_library_file(_ctx, nil), do: nil

  defp chosen_library_file(ctx, id) do
    Repo.one(
      from f in MediaFile,
        where: f.id == ^id and f.library_id == ^ctx.library.id and not f.missing
    )
  end

  defp find_library_file(ctx, sub, manual) do
    video = %{rel: sub.rel, guess: Parse.guess(Path.split(sub.rel))}

    with {:ok, m} <- ctx.kind.match(video, Map.drop(manual, ["file_id"])),
         {:ok, title} <- ctx.kind.catalogue(ctx.library, m.tmdb_id) do
      existing =
        case ctx.kind.resolve(video, m, title) do
          {:ok, a} -> ctx.kind.existing(a)
          _ -> []
        end

      case existing do
        [file] ->
          {:ok, sub, file}

        _ ->
          {:ask,
           library_subtitle_row(sub, %{
             "status" => "unpaired",
             "tmdb_id" => m.tmdb_id,
             "guess" => guess_info(video.guess),
             "reason" => "Which file in #{title_name(title)} is this subtitle for?",
             "library" => library_suggestions(title, video.guess)
           })}
      end
    else
      {:unmatched, %{reason: reason, candidates: candidates}} ->
        {:ask,
         library_subtitle_row(sub, %{
           "status" => "unmatched",
           "guess" => guess_info(video.guess),
           "reason" => reason,
           "candidates" => Enum.map(candidates, &Map.from_struct/1)
         })}

      {:error, message} ->
        {:error, message}
    end
  end

  defp library_subtitle_row(sub, extra) do
    Map.merge(
      %{"type" => "subtitle", "path" => sub.rel, "language" => subtitle_language(sub)},
      extra
    )
  end

  # The title's files, the one the subtitle's name points to first.
  defp library_suggestions(title, guess) do
    from(f in MediaFile, where: not f.missing, preload: :episodes)
    |> where_title(title)
    |> Repo.all()
    |> Enum.map(fn file ->
      numbers = Enum.map(file.episodes, &{&1.season_number, &1.episode_number})

      same? =
        is_integer(guess.season) and
          Enum.any?(guess.episodes, &({guess.season, &1} in numbers))

      {{not same?, file.role == "extra", Enum.min(numbers, fn -> {0, 0} end), file.path},
       %{
         "file_id" => file.id,
         "label" => library_label(file),
         "path" => Path.basename(file.path),
         "reason" => if(same?, do: "Same episode")
       }}
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp where_title(query, %Movie{id: id}), do: where(query, [f], f.movie_id == ^id)
  defp where_title(query, %Show{id: id}), do: where(query, [f], f.show_id == ^id)

  defp library_label(%MediaFile{role: "extra"} = file),
    do: "Extra · #{Naming.extra_dir(file.extra_kind)}: #{file.title}"

  defp library_label(%MediaFile{} = file) do
    file = Repo.preload(file, :episodes)

    case Enum.sort_by(file.episodes, &{&1.season_number, &1.episode_number}) do
      [] ->
        Path.basename(Path.rootname(file.path))

      [first | _] = episodes ->
        "S#{Naming.pad(first.season_number)}" <>
          Enum.map_join(episodes, &"E#{Naming.pad(&1.episode_number)}") <>
          if(first.name, do: " " <> first.name, else: "")
    end
  end

  # ---- Files the library or the release already has ---------------------------

  # An exact copy of a library file is a duplicate: the release waits for a
  # decision (replace it, keep both, or discard the release). Any other
  # file for an episode (or movie) that already has one waits for the user
  # to say how it joins it: as a part, another version, or instead of it
  # (see `Cinema.Import.Conflicts`).
  defp check_existing(ctx, assigned) do
    entries =
      assigned
      |> Enum.sort_by(fn {v, _} -> v.rel end)
      |> Enum.map(fn {v, a} ->
        versions = library_versions(ctx, a)
        %{video: v, a: a, versions: versions, copies: copies(ctx, v, versions)}
      end)

    duplicates? = Enum.any?(entries, &(&1.copies != []))

    case {duplicates?, ctx.item.decision} do
      {true, nil} ->
        infos =
          Enum.map(entries, fn %{video: v, a: a, copies: copies} ->
            file_info(v, %{
              "status" => if(copies == [], do: "matched", else: "duplicate"),
              "tmdb_id" => title_of(a).tmdb_id,
              "match" => ctx.kind.describe(a),
              "season" => a[:season],
              "episodes" => episode_numbers(a),
              "episode_label" => episode_label(a),
              "label" => describe_probe(v.probe),
              "existing" => copies |> Enum.flat_map(&parts_of/1) |> Enum.map(&existing_info/1)
            })
          end)

        {:hold, "duplicate", infos, "The library already has some of these."}

      {true, "discard"} ->
        {:discard, "Discarded; the release is in the trash."}

      {_, decision} ->
        settle_existing(ctx, entries, if(duplicates?, do: decision))
    end
  end

  # The library's versions of what an assignment holds, each standing as
  # its first part.
  defp library_versions(ctx, a), do: a |> ctx.kind.existing() |> Catalog.complete_versions()

  # The library versions that are exact copies of the video (one of their
  # files is): same size, then the same sample hash.
  defp copies(ctx, video, versions) do
    same_size =
      for version <- versions, f <- parts_of(version), f.size == video[:size], do: {version, f}

    case same_size do
      [] ->
        []

      found ->
        hash = FS.sample_hash(video.abs)

        found
        |> Enum.filter(fn {_version, f} -> hash != nil and library_hash(ctx, f) == hash end)
        |> Enum.map(&elem(&1, 0))
        |> Enum.uniq_by(& &1.id)
    end
  end

  # A library file's sample hash, computed (and kept) the first time it's needed.
  defp library_hash(_ctx, %MediaFile{sample_hash: hash}) when is_binary(hash), do: hash

  defp library_hash(ctx, file) do
    hash = FS.sample_hash(Path.join(ctx.library_dir, file.path))

    if hash,
      do: Repo.update_all(from(f in MediaFile, where: f.id == ^file.id), set: [sample_hash: hash])

    hash
  end

  defp parts_of(%MediaFile{parts: []} = file), do: [file]
  defp parts_of(%MediaFile{parts: parts}), do: parts

  # `decision` is about the exact copies: "replace" sends them to the trash,
  # "keep_both" keeps the new file as another version.
  defp settle_existing(ctx, entries, decision) do
    replaced =
      for e <- entries, decision == "replace", c <- e.copies, into: MapSet.new(), do: c.id

    videos =
      Enum.map(entries, fn %{video: v, a: a, versions: versions, copies: copies} ->
        choice = Map.get(ctx.item.manual, v.rel, %{})

        choice =
          if decision == "keep_both" and copies != [] and choice["as"] == nil,
            do: Map.put(choice, "as", "quality"),
            else: choice

        %{
          ref: "video:" <> v.rel,
          keys: keys(a),
          part: v.guess.part,
          choice: choice,
          library: for(f <- versions, f.id not in replaced, do: "file:#{f.id}")
        }
      end)

    placements = Conflicts.settle(videos)
    versions = for e <- entries, f <- e.versions, into: %{}, do: {"file:#{f.id}", f}

    if Enum.any?(placements, &match?({_, {:conflict, _}}, &1)) do
      infos =
        Enum.map(entries, fn %{video: v, a: a} ->
          case placements["video:" <> v.rel] do
            {:conflict, refs} ->
              file_info(v, %{
                "status" => "conflict",
                "tmdb_id" => title_of(a).tmdb_id,
                "match" => ctx.kind.describe(a),
                "season" => a[:season],
                "episodes" => episode_numbers(a),
                "episode_label" => episode_label(a),
                "label" => describe_probe(v.probe),
                "reason" => "#{ctx.kind.describe(a)} already has another file.",
                "conflicts" => Enum.map(refs, &conflict_info(&1, versions, entries))
              })

            placement ->
              ctx |> matched_info(v, a) |> Map.put("placement", placement_label(placement))
          end
        end)

      {:hold, "needs_match", infos, "Some videos need a choice."}
    else
      replace =
        for %{video: v, versions: vs} <- entries,
            targets =
              Enum.filter(vs, fn f ->
                f.id in replaced or placements["video:" <> v.rel] == {:replace, "file:#{f.id}"}
              end),
            targets != [],
            do: {v.rel, Enum.flat_map(targets, &parts_of/1)}

      {:ok,
       %{
         assigned: Enum.map(entries, &{&1.video, &1.a}),
         placements: placements,
         versions: versions,
         replace: replace
       }}
    end
  end

  # What an assignment holds, to tell which videos meet.
  defp keys(%{episodes: episodes}), do: Enum.map(episodes, &{:episode, &1.id})
  defp keys(%{movie: movie}), do: [{:movie, movie.id}]

  defp episode_numbers(%{episodes: episodes}), do: Enum.map(episodes, & &1.episode_number)
  defp episode_numbers(_a), do: nil

  defp conflict_info("file:" <> _ = ref, versions, _entries) do
    file = Map.fetch!(versions, ref)

    %{
      "ref" => ref,
      "in" => "library",
      "path" => file.path,
      "label" => existing_info(file)["label"],
      "parts" => length(parts_of(file))
    }
  end

  defp conflict_info("video:" <> rel = ref, _versions, entries) do
    v = Enum.find_value(entries, fn e -> e.video.rel == rel && e.video end)

    %{
      "ref" => ref,
      "in" => "release",
      "path" => rel,
      "label" => describe_probe(v.probe),
      "parts" => 1
    }
  end

  defp placement_label({:part, _root, _}), do: "Part"
  defp placement_label(:quality), do: "Another quality"
  defp placement_label({:alternate, name}), do: "Alternate · #{name}"
  defp placement_label({:replace, _}), do: "Replaces the old file"
  defp placement_label(_), do: nil

  defp existing_info(file),
    do: %{"path" => file.path, "size" => file.size, "label" => file_label(file)}

  @doc "How a library file is told from the others: `Extended 1080p hevc`."
  def file_label(file),
    do:
      [file.edition, file.version_label, file.video_codec]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

  defp describe_probe(%{video: %{codec: codec} = video}),
    do: "#{Probe.resolution_label(video)} #{codec}"

  defp describe_probe(_), do: nil

  # ---- Moving ---------------------------------------------------------------

  defp apply_plan(ctx, parts, plan, titles) do
    # A replaced file's subtitles stay and follow the new video.
    carried = Enum.flat_map(plan.replace, &release_library_file(ctx, &1))
    paired = plan.subtitles ++ carried

    with {:ok, placed, taken} <- place_videos(ctx, plan, paired),
         {:ok, extras} <- place_extras(ctx, parts.extra ++ plan.owned, plan, paired, taken) do
      leftovers = parts.leftover
      Enum.each(leftovers, &FS.trash(&1.abs, ctx.inbox, trash_label(ctx)))
      clean_up(ctx)

      (plan.assigned ++ Enum.map(plan.owned, &{&1, &1.owner}))
      |> Enum.flat_map(fn {_, a} -> List.wrap(a[:show]) end)
      |> Enum.uniq_by(& &1.id)
      |> Enum.each(&Store.touch_show/1)

      {:done,
       %{
         "titles" => Map.values(titles) |> Enum.map(&title_ref/1) |> Enum.uniq(),
         "videos" => length(placed),
         "subtitles" => length(plan.subtitles),
         "extras" => extras,
         "trashed" => length(leftovers)
       }}
    end
  end

  # The movie or show a file in the library belongs to.
  defp file_title(file) do
    file = Repo.preload(file, [:movie, :show])
    file.movie || file.show
  end

  defp title_ref(%Cinema.Catalog.Movie{id: id, tmdb_id: t}),
    do: %{"type" => "movie", "id" => id, "tmdb_id" => t}

  defp title_ref(%Cinema.Catalog.Show{id: id, tmdb_id: t}),
    do: %{"type" => "show", "id" => id, "tmdb_id" => t}

  defp trash_label(ctx), do: ctx.library.name

  defp place_videos(ctx, plan, paired) do
    numbers = part_numbers(plan)

    with :ok <- renumber_library_parts(plan, numbers) do
      plan.assigned
      |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {video, a}, {:ok, placed, taken} ->
        how = placing(plan, numbers, video)
        ext = String.downcase(Path.extname(video.rel))
        a = Map.put(a, :part, how.part)

        dest =
          unique(ctx, taken, fn n ->
            ctx.kind.destination(a, ext,
              label: version_label(how.label, video, n),
              part: how.part
            )
          end)

        with :ok <- move(video.abs, Path.join(ctx.library_dir, dest)) do
          {fields, episodes} = ctx.kind.file_fields(a)

          fields =
            Map.merge(fields, %{
              version_label: resolution(video),
              edition: how.edition,
              part_number: how.part,
              part_group: how.group,
              sample_hash: FS.sample_hash(Path.join(ctx.library_dir, dest))
            })

          file = insert_file(ctx, video, dest, fields, episodes)

          taken =
            place_subtitles(
              ctx,
              file,
              dest,
              subtitles_for(paired, video.rel),
              MapSet.put(taken, dest)
            )

          extract_subtitles(file)
          {:cont, {:ok, [{video, file} | placed], taken}}
        else
          error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, placed, taken} ->
          group_release_parts(plan, placed)
          {:ok, Enum.map(placed, &elem(&1, 1)), taken}

        error ->
          error
      end
    end
  end

  # How one video goes in: its label (a version's), edition, part and part
  # group (nil until its first part is in, for a video of the release).
  defp placing(plan, numbers, video) do
    case plan.placements["video:" <> video.rel] do
      {:part, root, _} ->
        lead = plan.versions[root]

        %{
          label: lead && lead.edition,
          edition: lead && lead.edition,
          part: numbers["video:" <> video.rel],
          group: lead && (lead.part_group || lead.id)
        }

      :quality ->
        %{label: resolution(video) || "version", edition: nil, part: nil, group: nil}

      {:alternate, name} ->
        %{label: name, edition: name, part: nil, group: nil}

      _ ->
        %{label: nil, edition: nil, part: nil, group: nil}
    end
  end

  # The number of every part, by ref: the library's parts of a video, then
  # the release's, each at the place asked for (`Cinema.Import.Parts`).
  defp part_numbers(plan) do
    plan.placements
    |> Enum.flat_map(fn
      {ref, {:part, root, wanted}} -> [{root, %{ref: ref, wanted: wanted}}]
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn {root, release} ->
      library =
        case plan.versions[root] do
          nil -> []
          lead -> for f <- parts_of(lead), do: %{ref: "file:#{f.id}", wanted: nil}
        end

      release = Enum.sort_by(release, & &1.ref)
      Parts.order(library ++ release) |> Map.to_list()
    end)
    |> Map.new()
  end

  # A library video gaining parts: its files take their new numbers (and
  # names) first, the last ones first so no name is in the way.
  defp renumber_library_parts(plan, numbers) do
    plan.versions
    |> Map.values()
    |> Enum.flat_map(fn lead ->
      for f <- parts_of(lead),
          n = numbers["file:#{f.id}"],
          n != nil and n != f.part_number,
          do: {f, n, lead.part_group || lead.id}
    end)
    |> Enum.sort_by(fn {_f, n, _group} -> -n end)
    |> Enum.reduce_while(:ok, fn {file, n, group}, :ok ->
      case Manage.renumber_part(file, n, group) do
        {:ok, _} -> {:cont, :ok}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  # Parts of a video that's new with the release share the id of its first
  # part as their group.
  defp group_release_parts(plan, placed) do
    by_ref = Map.new(placed, fn {video, file} -> {"video:" <> video.rel, file} end)

    plan.placements
    |> Enum.flat_map(fn
      {ref, {:part, "video:" <> _ = root, _}} -> [{root, ref}]
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.each(fn {_root, refs} ->
      ids = refs |> Enum.map(&by_ref[&1]) |> Enum.reject(&is_nil/1) |> Enum.map(& &1.id)
      group = Enum.min(ids, fn -> nil end)

      if group,
        do: Repo.update_all(from(f in MediaFile, where: f.id in ^ids), set: [part_group: group])
    end)
  end

  defp resolution(video), do: Probe.resolution_label(video.probe && video.probe.video)

  # Labels tell versions apart: "2160p", or "1080p 2" when the label is taken.
  defp version_label(nil, _video, 1), do: nil
  defp version_label(nil, video, n), do: version_label(resolution(video) || "version", video, n)
  defp version_label(label, _video, 1), do: label
  defp version_label(label, _video, n), do: "#{label} #{n}"

  # The first name from `name_for.(1)`, `name_for.(2)`… not on disk or planned.
  # `own` is where the file already is, which counts as free.
  defp unique(ctx, taken, name_for, own \\ nil) do
    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(name_for)
    |> Enum.find(fn rel ->
      abs = Path.join(ctx.library_dir, rel)
      not MapSet.member?(taken, rel) and (abs == own or not File.exists?(abs))
    end)
  end

  # Subtitles from the release, or carried over from a replaced file (which
  # are already in the library and may keep their place).
  defp place_subtitles(ctx, file, video_dest, subs, taken) do
    base = Path.rootname(video_dest)

    Enum.reduce(subs, taken, fn {sub, _target, info}, taken ->
      ext = String.downcase(Path.extname(sub.abs))

      dest =
        unique(
          ctx,
          taken,
          fn n ->
            Naming.subtitle_file(base, ext, Keyword.new(Map.put(info, :n, if(n > 1, do: n))))
          end,
          sub.abs
        )

      to = Path.join(ctx.library_dir, dest)

      case if(to == sub.abs, do: :ok, else: move(sub.abs, to)) do
        :ok ->
          Repo.insert!(%SubtitleFile{
            file_id: file.id,
            path: dest,
            language: info.language,
            forced: info.forced,
            sdh: info.sdh,
            source: sub[:source] || "release",
            original_name: sub[:original_name] || Path.basename(sub.rel)
          })

          MapSet.put(taken, dest)

        {:error, reason} ->
          Logger.warning("couldn't move subtitle #{sub.rel}: #{inspect(reason)}")
          taken
      end
    end)
  end

  defp subtitles_for(paired, rel), do: Enum.filter(paired, fn {_, t, _} -> t.rel == rel end)

  # Extras go with the title chosen for them, or else with the title of the
  # main video they sit closest to.
  defp place_extras(ctx, extras, plan, paired, taken) do
    owners = plan.assigned ++ Enum.map(plan.owned, &{&1, &1.owner})

    Enum.reduce_while(extras, {:ok, 0, taken}, fn extra, {:ok, count, taken} ->
      a = extra[:owner] || nearest_owner(owners, extra)
      title = title_of(a)
      season = if a[:show], do: if(extra[:owner], do: a.season, else: extra.guess.season)

      name =
        if extra[:owner],
          do: a.extra_title,
          else: Parse.extra_title(extra.rel, title_name(title), embedded_title(extra))

      dir = Path.join(ctx.kind.extras_dir(title, season), Naming.extra_dir(extra.extra_kind))
      ext = String.downcase(Path.extname(extra.rel))

      dest =
        unique(ctx, taken, fn n ->
          Path.join(dir, Naming.extra_file(if(n > 1, do: "#{name} #{n}", else: name), ext))
        end)

      with :ok <- move(extra.abs, Path.join(ctx.library_dir, dest)) do
        fields = %{
          role: "extra",
          movie_id: a[:movie] && a.movie.id,
          show_id: a[:show] && a.show.id,
          season_number: season,
          extra_kind: extra.extra_kind,
          title: name
        }

        file = insert_file(ctx, extra, dest, fields, [])

        taken =
          place_subtitles(
            ctx,
            file,
            dest,
            subtitles_for(paired, extra.rel),
            MapSet.put(taken, dest)
          )

        {:cont, {:ok, count + 1, taken}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, count, _} -> {:ok, count}
      error -> error
    end
  end

  defp nearest_owner(owners, extra) do
    {_video, a} = Enum.max_by(owners, fn {v, _} -> common_depth(v.rel, extra.rel) end)
    a
  end

  defp common_depth(a, b) do
    Enum.zip(Path.split(Path.dirname(a)), Path.split(Path.dirname(b)))
    |> Enum.take_while(fn {x, y} -> x == y end)
    |> length()
  end

  defp move(from, to) do
    case FS.move(from, to) do
      :ok -> :ok
      {:error, {:exists, path}} -> {:error, "#{path} already exists."}
      {:error, reason} -> {:error, "Couldn't move #{Path.basename(from)}: #{inspect(reason)}"}
    end
  end

  # Text tracks inside the video are converted ahead of the first play
  # (it means reading the whole file).
  @text_subtitles ~w(subrip srt ass ssa webvtt mov_text text)
  defp extract_subtitles(%{probe: %{subtitles: tracks}} = file) do
    if Enum.any?(tracks, &(&1.codec in @text_subtitles)),
      do: Oban.insert(Cinema.Subtitles.Extract.new(%{file_id: file.id}))
  end

  defp extract_subtitles(_file), do: :ok

  defp insert_file(ctx, video, dest, fields, episodes) do
    probe = video[:probe]
    video_stream = probe && probe.video
    stat = File.stat!(Path.join(ctx.library_dir, dest), time: :posix)

    file =
      %MediaFile{
        library_id: ctx.library.id,
        path: dest,
        original_path: Path.join(["Inbox", ctx.library.dir_name, video.rel]),
        original_name: Path.basename(video.rel),
        size: stat.size,
        mtime: stat.mtime,
        duration: probe && probe.duration,
        width: video_stream && video_stream.width,
        height: video_stream && video_stream.height,
        video_codec: video_stream && video_stream.codec,
        probe: probe && Map.delete(probe, :raw) |> Map.put(:streams, probe.raw["streams"]),
        imported_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
      |> struct(fields)
      |> Repo.insert!()

    rows = Enum.map(episodes, &%{file_id: file.id, episode_id: &1.id})
    if rows != [], do: Repo.insert_all("file_episodes", rows)
    file
  end

  # Replacing: the old video goes to the trash and its row is forgotten; its
  # subtitles stay where they are and are returned to follow `video_rel`.
  defp release_library_file(ctx, {video_rel, files}) do
    Enum.flat_map(files, fn %MediaFile{} = file ->
      file = Repo.preload(file, :subtitles)
      abs = Path.join(ctx.library_dir, file.path)
      if File.exists?(abs), do: FS.trash(abs, ctx.library_dir, ctx.library.name)
      Repo.delete!(file)

      for sub <- file.subtitles,
          sub_abs = Path.join(ctx.library_dir, sub.path),
          File.exists?(sub_abs) do
        {%{
           abs: sub_abs,
           rel: sub.path,
           source: sub.source,
           original_name: sub.original_name
         }, %{rel: video_rel}, %{language: sub.language, forced: sub.forced, sdh: sub.sdh}}
      end
    end)
  end

  defp clean_up(ctx) do
    if File.dir?(ctx.root) do
      ctx.root |> dirs_deepest_first() |> Enum.each(&File.rmdir/1)
    end
  end

  defp dirs_deepest_first(dir) do
    children =
      case File.ls(dir) do
        {:ok, names} -> names |> Enum.map(&Path.join(dir, &1)) |> Enum.filter(&File.dir?/1)
        _ -> []
      end

    Enum.flat_map(children, &dirs_deepest_first/1) ++ [dir]
  end

  # ---- Outcome ----------------------------------------------------------------

  defp finish(item, {:done, result}) do
    item = put_status(item, status: "done", files: [], message: nil, result: result)
    after_import(item, result)
    item
  end

  defp finish(item, {:hold, status, files, message}),
    do: put_status(item, status: status, files: files, message: message)

  defp finish(item, {:error, message}), do: put_status(item, status: "failed", message: message)
  defp finish(item, {:gone, message}), do: put_status(item, status: "discarded", message: message)

  defp finish(item, {:discard, message}) do
    ctx = context(item)
    if File.exists?(ctx.root), do: FS.trash(ctx.root, ctx.inbox, trash_label(ctx))
    put_status(item, status: "discarded", files: [], message: message)
  end

  # A show's seasons taken from other TMDB entries bring those entries'
  # episode details and images along.
  defp after_import(item, %{"titles" => titles}) do
    sources =
      for %{"type" => "show", "tmdb_id" => id} <- titles,
          source <- SeasonSource.source_ids(item.library_id, id),
          do: %{"type" => "show", "tmdb_id" => source}

    for %{"type" => type, "tmdb_id" => tmdb_id} <- Enum.uniq(titles ++ sources) do
      Oban.insert(
        Cinema.Images.new(%{"type" => type, "tmdb_id" => tmdb_id, "scope" => "primary"},
          priority: 0
        )
      )

      if type == "show",
        do: Oban.insert(Cinema.Import.EpisodeDetails.new(%{"tmdb_id" => tmdb_id})),
        else:
          Oban.insert(
            Cinema.Images.new(%{"type" => type, "tmdb_id" => tmdb_id, "scope" => "all"},
              priority: 3
            )
          )
    end

    Phoenix.PubSub.broadcast(Cinema.PubSub, "library", :library_changed)
  end

  defp put_status(item, changes) do
    # Stored as JSON: keep the in-memory item the same as a reloaded one.
    changes = Keyword.replace_lazy(changes, :files, &JSON.decode!(JSON.encode!(&1)))
    item = item |> Ecto.Changeset.change(changes) |> Repo.update!()
    Phoenix.PubSub.broadcast(Cinema.PubSub, "imports", {:import, item.id, item.status})
    item
  end

  @doc "A readable message for a failed TMDB request."
  def tmdb_error({:error, :no_token}),
    do:
      {:error,
       "TMDB_TOKEN isn't set, so nothing can be matched. Add it to the env file and restart."}

  def tmdb_error({:error, {:http, 401}}), do: {:error, "TMDB refused the token in TMDB_TOKEN."}

  def tmdb_error({:error, {:http, status}}),
    do: {:error, "TMDB answered with an error (HTTP #{status}); trying again later may work."}

  def tmdb_error({:error, %{__exception__: true} = e}),
    do: {:error, "Couldn't reach TMDB: #{Exception.message(e)}"}

  def tmdb_error({:error, reason}), do: {:error, "Couldn't reach TMDB: #{inspect(reason)}"}

  @doc false
  def held_query, do: from(i in Item, where: i.status in ^Item.held())
end
