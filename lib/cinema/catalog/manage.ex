defmodule Cinema.Catalog.Manage do
  @moduledoc """
  Changing what's in a library from its pages: removing files (they go to
  the trash, never deleted), refreshing a title's metadata, fixing a wrong
  match, which catalogues the right title and renames the files, and making
  a show's extra one of its episodes.
  """
  import Ecto.Query
  alias Cinema.{FS, Libraries, Naming, Probe, Repo}
  alias Cinema.Catalog.{Episode, MediaFile, Movie, SeasonSource, Show, Store}
  alias Cinema.Import.{Kind, Movies, Shows}
  alias Cinema.Progress

  # ---- Remove ------------------------------------------------------------------

  @doc """
  Moves one video (and its subtitles) to the trash and forgets it: every
  part of it, when it's split over several files.
  """
  def remove_file(%MediaFile{} = file) do
    file = Repo.preload(file, :library)
    dir = Libraries.dir(file.library)

    files =
      case file.part_group do
        nil -> [file]
        group -> Repo.all(from f in MediaFile, where: f.part_group == ^group)
      end

    for f <- Repo.preload(files, :subtitles) do
      for path <- [f.path | Enum.map(f.subtitles, & &1.path)] do
        abs = Path.join(dir, path)
        if File.exists?(abs), do: FS.trash(abs, dir, file.library.name)
        FS.remove_empty_dirs(Path.dirname(abs), dir)
      end

      Repo.delete!(f)
    end

    changed()
  end

  @doc """
  Makes a library video part `n` of the video whose parts share `group`:
  it's renamed to match (` - partN`), with its subtitles.
  """
  def renumber_part(%MediaFile{} = file, n, group) do
    file = Repo.preload(file, [:library, :subtitles, :movie, :show, :episodes], force: true)

    assignment =
      case file do
        %{movie: %Movie{} = movie} ->
          %{movie: movie, part: n}

        %{show: %Show{} = show, episodes: [first | _] = episodes} ->
          %{
            show: show,
            season: file.season_number || first.season_number,
            episodes: Enum.sort_by(episodes, & &1.episode_number),
            part: n
          }
      end

    dest =
      Kind.for(file.library).destination(
        assignment,
        String.downcase(Path.extname(file.path)),
        label: file_label(file),
        part: n
      )

    Repo.transaction(fn ->
      move_file(file.library, file, fn _ -> dest end, part_number: n, part_group: group)
    end)
  end

  @doc "Moves every file of a movie or show to the trash and forgets the title."
  def remove_title(%{__struct__: type} = title) when type in [Movie, Show] do
    title = Repo.preload(title, :library)
    dir = Libraries.dir(title.library)
    title_dir = Path.join(dir, title.dir_path)

    if File.exists?(title_dir), do: FS.trash(title_dir, dir, title.library.name)
    Repo.delete!(title)
    changed()
  end

  # ---- Refresh -------------------------------------------------------------------

  @doc "Asks TMDB again for a title's data (and its seasons and episodes)."
  def refresh(%{__struct__: type} = title) when type in [Movie, Show] do
    title = Repo.preload(title, :library)

    with {:ok, updated} <-
           Kind.for(title.library).catalogue(title.library, title.tmdb_id, force: true) do
      changed()
      {:ok, updated}
    end
  end

  # ---- Fix match -------------------------------------------------------------------

  @doc """
  Makes a title's files belong to another TMDB title: catalogues it, moves
  and renames the files, and keeps the progress.

  * Movie: if the library already has the other movie, the files join it.
  * Show: every episode file must have its season and episode numbers in
    the new show, or nothing changes.
  """
  def fix_match(%Movie{tmdb_id: id} = movie, id), do: refresh(movie)

  def fix_match(%Movie{} = movie, tmdb_id) do
    movie = Repo.preload(movie, :library)

    existed? =
      Repo.exists?(
        from m in Movie, where: m.library_id == ^movie.library_id and m.tmdb_id == ^tmdb_id
      )

    with {:ok, target} <- Movies.catalogue(movie.library, tmdb_id, force: true) do
      files = Repo.all(from f in MediaFile, where: f.movie_id == ^movie.id, preload: :subtitles)
      old_prefix = Naming.with_year(movie.title, movie.year)
      new_prefix = Naming.with_year(target.title, target.year)

      result =
        Repo.transaction(fn ->
          Enum.each(files, fn file ->
            move_file(
              movie.library,
              file,
              fn path ->
                path
                |> Path.relative_to(movie.dir_path)
                |> rename_prefix(old_prefix, new_prefix)
                |> then(&Path.join(target.dir_path, &1))
              end,
              movie_id: target.id
            )
          end)

          unless existed?,
            do: Repo.update!(Ecto.Changeset.change(target, added_at: movie.added_at))

          move_progress("movie", movie.id, target.id)
          Repo.delete!(movie)
          target
        end)

      cleanup(movie.library, movie.dir_path)
      changed()
      result
    end
  end

  def fix_match(%Show{tmdb_id: id} = show, id), do: refresh(show)

  def fix_match(%Show{} = show, tmdb_id) do
    show = Repo.preload(show, :library)
    sources = SeasonSource.for_show(show)

    # The new show keeps the type and the seasons taken from other entries.
    with {:ok, target} <- Shows.catalogue(show.library, tmdb_id, force: true, sources: sources),
         :ok <- SeasonSource.copy(sources, target),
         {:ok, target} <- Repo.update(Ecto.Changeset.change(target, kind: show.kind)),
         files =
           Repo.all(
             from f in MediaFile, where: f.show_id == ^show.id, preload: [:subtitles, :episodes]
           ),
         {:ok, plan} <- plan_episodes(files, target) do
      result =
        Repo.transaction(fn ->
          for {file, episodes} <- plan do
            if file.role == "episode" do
              season = hd(episodes).season_number
              label = file_label(file)

              dest =
                Shows.destination(
                  %{show: target, season: season, episodes: episodes},
                  Path.extname(file.path),
                  label: label,
                  part: file.part_number
                )

              move_file(show.library, file, fn _ -> dest end, show_id: target.id)
              Repo.delete_all(from fe in "file_episodes", where: fe.file_id == ^file.id)

              Repo.insert_all(
                "file_episodes",
                Enum.map(episodes, &%{file_id: file.id, episode_id: &1.id})
              )

              for {old, new} <-
                    Enum.zip(Enum.sort_by(file.episodes, & &1.episode_number), episodes),
                  do: move_progress("episode", old.id, new.id)
            else
              move_file(
                show.library,
                file,
                &Path.join(target.dir_path, Path.relative_to(&1, show.dir_path)),
                show_id: target.id
              )
            end
          end

          Repo.delete!(show)
          Store.touch_show(target)
          target
        end)

      cleanup(show.library, show.dir_path)
      changed()
      result
    end
  end

  defp plan_episodes(files, target) do
    {plan, missing} =
      Enum.reduce(files, {[], []}, fn
        %{role: "episode", episodes: [first | _] = eps} = file, {plan, missing} ->
          numbers = eps |> Enum.map(& &1.episode_number) |> Enum.sort()
          found = Store.episodes(target, first.season_number, numbers)

          if length(found) == length(numbers),
            do: {[{file, found} | plan], missing},
            else:
              {plan, ["S#{Naming.pad(first.season_number)}E#{Naming.pad(hd(numbers))}" | missing]}

        file, {plan, missing} ->
          {[{file, []} | plan], missing}
      end)

    case Enum.uniq(missing) do
      [] ->
        {:ok, Enum.reverse(plan)}

      codes ->
        {:error,
         "#{target.name} has no #{Enum.join(Enum.sort(codes), ", ")}; nothing was changed."}
    end
  end

  # ---- Extra to episode ------------------------------------------------------------

  @doc """
  Makes a show's extra the file of one of its episodes, which is how a
  special filed as an extra (it had no episode number, or sat in an extras
  folder) finds its place: the video moves, with its subtitles, into the
  episode's season folder under the episode's name, and plays as that
  episode from then on.
  """
  def extra_to_episode(
        %MediaFile{role: "extra", show_id: show_id} = file,
        %Episode{show_id: show_id} = episode
      )
      when is_integer(show_id) do
    file = Repo.preload(file, [:library, :subtitles, :show])
    dir = Libraries.dir(file.library)
    old_dir = Path.dirname(file.path)

    dest =
      Shows.destination(
        %{show: file.show, season: episode.season_number, episodes: [episode]},
        String.downcase(Path.extname(file.path)),
        []
      )

    result =
      Repo.transaction(fn ->
        moved =
          move_file(file.library, file, fn _ -> dest end,
            role: "episode",
            season_number: episode.season_number,
            extra_kind: nil,
            title: nil,
            version_label: Probe.resolution_label(%{width: file.width, height: file.height})
          )

        Repo.insert_all("file_episodes", [%{file_id: moved.id, episode_id: episode.id}])
        moved
      end)

    # The extras folder it leaves, if nothing else is in it.
    FS.remove_empty_dirs(Path.join(dir, old_dir), dir)
    changed()
    result
  end

  def extra_to_episode(%MediaFile{role: "extra"}, %Episode{}),
    do: {:error, "That episode is of another show."}

  def extra_to_episode(%MediaFile{}, _episode),
    do: {:error, "Only an extra can become an episode."}

  # The " - 2160p" (or " - Extended") a version's name ends with, before
  # its " - partN", if it has one.
  defp file_label(%{path: path} = file) do
    name = Regex.replace(~r/ - part\d+$/, Path.rootname(path), "")

    [file.edition, file.version_label]
    |> Enum.find(&(is_binary(&1) and String.ends_with?(name, " - " <> &1)))
  end

  defp rename_prefix(rel, old, new) do
    base = Path.basename(rel)

    renamed =
      if String.starts_with?(base, old),
        do: new <> String.replace_prefix(base, old, ""),
        else: base

    case Path.dirname(rel) do
      "." -> renamed
      dir -> Path.join(dir, renamed)
    end
  end

  # Moves a file to `dest_for.(path)` (a free name next to it if taken) with
  # its subtitles, which follow the video's new name.
  defp move_file(library, file, dest_for, fields) do
    dir = Libraries.dir(library)
    dest = free_path(dir, dest_for.(file.path), file.path)
    :ok = relocate(dir, file.path, dest)

    for sub <- file.subtitles do
      suffix = String.replace_prefix(sub.path, Path.rootname(file.path), "")
      sub_dest = free_path(dir, Path.rootname(dest) <> suffix, sub.path)
      :ok = relocate(dir, sub.path, sub_dest)
      Repo.update!(Ecto.Changeset.change(sub, path: sub_dest))
    end

    Repo.update!(Ecto.Changeset.change(file, Keyword.put(fields, :path, dest)))
  end

  defp relocate(_dir, same, same), do: :ok

  defp relocate(dir, from, to) do
    case FS.move(Path.join(dir, from), Path.join(dir, to)) do
      :ok ->
        :ok

      {:error, reason} ->
        Repo.rollback("Couldn't move #{Path.basename(from)}: #{inspect(reason)}")
    end
  end

  defp free_path(_dir, same, same), do: same

  defp free_path(dir, wanted, _current) do
    ext = Path.extname(wanted)
    base = Path.rootname(wanted)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> wanted
      n -> "#{base} - #{n}#{ext}"
    end)
    |> Enum.find(&(not File.exists?(Path.join(dir, &1))))
  end

  defp move_progress(type, from, to) do
    unless Progress.get(type, to) do
      Repo.update_all(from(p in Progress.Row, where: p.item_type == ^type and p.item_id == ^from),
        set: [item_id: to]
      )
    end
  end

  defp cleanup(library, dir_path) do
    dir = Libraries.dir(library)
    abs = Path.join(dir, dir_path)

    if File.dir?(abs) do
      abs |> dirs_deepest_first() |> Enum.each(&File.rmdir/1)
    end
  end

  defp dirs_deepest_first(dir) do
    children = dir |> File.ls!() |> Enum.map(&Path.join(dir, &1)) |> Enum.filter(&File.dir?/1)
    Enum.flat_map(children, &dirs_deepest_first/1) ++ [dir]
  end

  defp changed, do: Phoenix.PubSub.broadcast(Cinema.PubSub, "library", :library_changed)
end
