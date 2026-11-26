defmodule Cinema.Import.Run do
  @moduledoc """
  Imports one release from an inbox.

  1. Lists and classifies its files (`Cinema.Import.Release`).
  2. Matches every main video to a title; if any can't be matched, the whole
     release waits in the inbox for the user (`needs_match`).
  3. Catalogues the titles (stored metadata first) and settles which episode
     each video is.
  4. Probes the videos and looks for duplicates already in the library; if
     there are some, the release waits for a decision (`duplicate`).
  5. Moves videos, subtitles and extras into the library, recording each
     file's original name, and sends everything else to the trash.

  Each file's row is written right after the file is moved, so the database
  matches the disk even if a run stops halfway; running again picks up
  whatever is still in the inbox.
  """
  require Logger
  import Ecto.Query

  alias Cinema.{FS, Libraries, Naming, Probe, Repo}
  alias Cinema.Catalog.{MediaFile, Store, SubtitleFile}
  alias Cinema.Import.{Item, Kind, Release}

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
    with :ok <- present(ctx),
         files = Release.files(ctx.root, ctx.inbox),
         %{video: [_ | _]} = parts <- Release.classify(files) |> no_videos(),
         {:ok, matched} <- match_all(ctx, parts.video),
         {:ok, titles} <- catalogue_all(ctx, matched),
         {:ok, assigned} <- resolve_all(ctx, matched, titles),
         assigned = probe_all(assigned),
         {:ok, plan} <- check_duplicates(ctx, assigned) do
      apply_plan(ctx, parts, plan, titles)
    end
  end

  defp present(%{root: root}),
    do: if(File.exists?(root), do: :ok, else: {:gone, "It's no longer in the inbox."})

  defp no_videos(%{video: []}),
    do: {:error, "There's no video here to import (extras alone aren't imported)."}

  defp no_videos(parts), do: parts

  # ---- Matching -----------------------------------------------------------

  defp match_all(ctx, videos) do
    results = Enum.map(videos, &{&1, ctx.kind.match(&1, Map.get(ctx.item.manual, &1.rel, %{}))})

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

  defp describe_match({video, {:ok, match}}),
    do: file_info(video, %{"status" => "matched", "tmdb_id" => match.tmdb_id})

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
        "path" => video.rel,
        "size" => video.size,
        "guess" => %{
          "title" => guess.title,
          "year" => guess.year,
          "season" => guess.season,
          "episodes" => guess.episodes,
          "absolute" => guess.absolute
        }
      },
      extra
    )
  end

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

  defp resolve_all(ctx, matched, titles) do
    results =
      Enum.map(matched, fn {v, m} ->
        {v, m, ctx.kind.resolve(v, m, Map.fetch!(titles, m.tmdb_id))}
      end)

    if Enum.all?(results, &match?({_, _, {:ok, _}}, &1)) do
      {:ok, Enum.map(results, fn {v, _m, {:ok, a}} -> {v, a} end)}
    else
      infos =
        Enum.map(results, fn
          {v, m, {:ok, a}} ->
            file_info(v, %{
              "status" => "matched",
              "tmdb_id" => m.tmdb_id,
              "match" => ctx.kind.describe(a)
            })

          {v, m, {:unmatched, reason}} ->
            file_info(v, %{"status" => "unmatched", "tmdb_id" => m.tmdb_id, "reason" => reason})
        end)

      {:hold, "needs_match", infos, "Some videos need to be matched by hand."}
    end
  end

  defp probe_all(assigned) do
    Enum.map(assigned, fn {video, a} ->
      case Probe.run(video.abs) do
        {:ok, probe} ->
          {Map.put(video, :probe, probe), a}

        {:error, reason} ->
          Logger.warning("can't probe #{video.rel}: #{reason}")
          {Map.put(video, :probe, nil), a}
      end
    end)
  end

  # ---- Duplicates -----------------------------------------------------------

  defp check_duplicates(ctx, assigned) do
    with_existing = Enum.map(assigned, fn {v, a} -> {v, a, ctx.kind.existing(a)} end)
    duplicates? = Enum.any?(with_existing, fn {_, _, existing} -> existing != [] end)

    case {duplicates?, ctx.item.decision} do
      {false, _} ->
        {:ok, %{assigned: assigned, label_versions?: false, replace: []}}

      {true, nil} ->
        infos =
          Enum.map(with_existing, fn {v, a, existing} ->
            file_info(v, %{
              "status" => if(existing == [], do: "matched", else: "duplicate"),
              "match" => ctx.kind.describe(a),
              "label" => describe_probe(v.probe),
              "existing" => Enum.map(existing, &existing_info/1)
            })
          end)

        {:hold, "duplicate", infos, "The library already has some of these."}

      {true, "discard"} ->
        {:discard, "Discarded; the release is in the trash."}

      {true, "replace"} ->
        {:ok,
         %{
           assigned: assigned,
           label_versions?: false,
           replace: Enum.flat_map(with_existing, &elem(&1, 2))
         }}

      {true, "keep_both"} ->
        {:ok, %{assigned: assigned, label_versions?: true, replace: []}}
    end
  end

  defp existing_info(file),
    do: %{
      "path" => file.path,
      "size" => file.size,
      "label" =>
        [file.version_label, file.video_codec] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
    }

  defp describe_probe(%{video: %{codec: codec} = video}),
    do: "#{Probe.resolution_label(video)} #{codec}"

  defp describe_probe(_), do: nil

  # ---- Moving ---------------------------------------------------------------

  defp apply_plan(ctx, parts, plan, titles) do
    Enum.each(plan.replace, &trash_library_file(ctx, &1))

    {paired, unpaired} =
      Release.pair_subtitles(parts.subtitle, Enum.map(plan.assigned, &elem(&1, 0)))

    with {:ok, placed, taken} <- place_videos(ctx, plan, paired),
         {:ok, extras} <- place_extras(ctx, parts.extra, plan.assigned, taken) do
      leftovers = parts.leftover ++ unpaired
      Enum.each(leftovers, &FS.trash(&1.abs, ctx.inbox, trash_label(ctx)))
      clean_up(ctx)

      plan.assigned
      |> Enum.flat_map(fn {_, a} -> List.wrap(a[:show]) end)
      |> Enum.uniq_by(& &1.id)
      |> Enum.each(&Store.touch_show/1)

      {:done,
       %{
         "titles" => Map.values(titles) |> Enum.map(&title_ref/1) |> Enum.uniq(),
         "videos" => length(placed),
         "extras" => extras,
         "trashed" => length(leftovers)
       }}
    end
  end

  defp title_ref(%Cinema.Catalog.Movie{id: id, tmdb_id: t}),
    do: %{"type" => "movie", "id" => id, "tmdb_id" => t}

  defp title_ref(%Cinema.Catalog.Show{id: id, tmdb_id: t}),
    do: %{"type" => "show", "id" => id, "tmdb_id" => t}

  defp trash_label(ctx), do: ctx.library.name

  defp place_videos(ctx, plan, paired) do
    Enum.reduce_while(plan.assigned, {:ok, [], MapSet.new()}, fn {video, a},
                                                                 {:ok, placed, taken} ->
      ext = String.downcase(Path.extname(video.rel))

      label =
        if plan.label_versions?, do: Probe.resolution_label(video.probe && video.probe.video)

      dest =
        unique(ctx, taken, fn n ->
          ctx.kind.destination(a, ext, label: version_label(label, video, n))
        end)

      with :ok <- move(video.abs, Path.join(ctx.library_dir, dest)) do
        {fields, episodes} = ctx.kind.file_fields(a)

        file =
          insert_file(
            ctx,
            video,
            dest,
            Map.put(fields, :version_label, label || resolution(video)),
            episodes
          )

        taken =
          place_subtitles(
            ctx,
            file,
            dest,
            Enum.filter(paired, fn {_, v, _} -> v.rel == video.rel end),
            MapSet.put(taken, dest)
          )

        extract_subtitles(file)
        {:cont, {:ok, [file | placed], taken}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp resolution(video), do: Probe.resolution_label(video.probe && video.probe.video)

  # Labels tell versions apart: "2160p", or "1080p 2" when the label is taken.
  defp version_label(nil, _video, 1), do: nil
  defp version_label(nil, video, n), do: version_label(resolution(video) || "version", video, n)
  defp version_label(label, _video, 1), do: label
  defp version_label(label, _video, n), do: "#{label} #{n}"

  # The first name from `name_for.(1)`, `name_for.(2)`… not on disk or planned.
  defp unique(ctx, taken, name_for) do
    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(name_for)
    |> Enum.find(
      &(not MapSet.member?(taken, &1) and not File.exists?(Path.join(ctx.library_dir, &1)))
    )
  end

  defp place_subtitles(ctx, file, video_dest, subs, taken) do
    base = Path.rootname(video_dest)

    Enum.reduce(subs, taken, fn {sub, _video, info}, taken ->
      ext = String.downcase(Path.extname(sub.rel))

      dest =
        unique(ctx, taken, fn n ->
          Naming.subtitle_file(base, ext, Keyword.new(Map.put(info, :n, if(n > 1, do: n))))
        end)

      case move(sub.abs, Path.join(ctx.library_dir, dest)) do
        :ok ->
          Repo.insert!(%SubtitleFile{
            file_id: file.id,
            path: dest,
            language: info.language,
            forced: info.forced,
            sdh: info.sdh,
            source: "release",
            original_name: Path.basename(sub.rel)
          })

          MapSet.put(taken, dest)

        {:error, reason} ->
          Logger.warning("couldn't move subtitle #{sub.rel}: #{inspect(reason)}")
          taken
      end
    end)
  end

  # Extras go with the title of the main video they sit closest to.
  defp place_extras(ctx, extras, assigned, taken) do
    Enum.reduce_while(extras, {:ok, 0, taken}, fn extra, {:ok, count, taken} ->
      {_video, a} = Enum.max_by(assigned, fn {v, _} -> common_depth(v.rel, extra.rel) end)
      title = a[:movie] || a[:show]

      dir =
        Path.join(
          ctx.kind.extras_dir(title, a[:show] && extra.guess.season),
          Naming.extra_dir(extra.extra_kind)
        )

      name = Naming.sanitize(Path.rootname(Path.basename(extra.rel)))
      ext = String.downcase(Path.extname(extra.rel))

      dest =
        unique(ctx, taken, fn n ->
          Path.join(dir, name <> if(n > 1, do: " #{n}", else: "") <> ext)
        end)

      with :ok <- move(extra.abs, Path.join(ctx.library_dir, dest)) do
        fields = %{
          role: "extra",
          movie_id: a[:movie] && a.movie.id,
          show_id: a[:show] && a.show.id,
          season_number: a[:show] && extra.guess.season,
          extra_kind: extra.extra_kind,
          title: name
        }

        probe =
          case Probe.run(Path.join(ctx.library_dir, dest)) do
            {:ok, p} -> p
            _ -> nil
          end

        insert_file(ctx, Map.put(extra, :probe, probe), dest, fields, [])
        {:cont, {:ok, count + 1, MapSet.put(taken, dest)}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, count, _} -> {:ok, count}
      error -> error
    end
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

  defp trash_library_file(ctx, %MediaFile{} = file) do
    file = Repo.preload(file, :subtitles)

    for path <- [file.path | Enum.map(file.subtitles, & &1.path)] do
      abs = Path.join(ctx.library_dir, path)
      if File.exists?(abs), do: FS.trash(abs, ctx.library_dir, ctx.library.name)
      FS.remove_empty_dirs(Path.dirname(abs), ctx.library_dir)
    end

    Repo.delete!(file)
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

  defp after_import(_item, %{"titles" => titles}) do
    for %{"type" => type, "tmdb_id" => tmdb_id} <- titles do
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
