defmodule Cinema.FS do
  @moduledoc """
  Moving files without ever overwriting one.

  A move makes a hard link at the destination, which fails if anything is
  already there, then removes the source: the check and the move are one
  step. Where links aren't possible (another filesystem, or one without hard
  links) the file is copied to a temporary name, checked by size, renamed
  into place and the source removed.
  """

  @sample_bytes 4 * 1024 * 1024

  @doc """
  A hash of a file's size and three 4 MB samples (its start, middle and
  end), as hex: equal for exact copies, and fast on any size. `nil` when the
  file can't be read.
  """
  def sample_hash(path) do
    with {:ok, %{size: size}} <- File.stat(path),
         {:ok, io} <- File.open(path, [:read, :binary]) do
      try do
        offsets =
          Enum.uniq([
            0,
            max(div(size, 2) - div(@sample_bytes, 2), 0),
            max(size - @sample_bytes, 0)
          ])

        offsets
        |> Enum.map(fn at ->
          case :file.pread(io, at, @sample_bytes) do
            {:ok, data} -> data
            :eof -> ""
          end
        end)
        |> then(&[Integer.to_string(size) | &1])
        |> then(&:crypto.hash(:sha256, &1))
        |> Base.encode16(case: :lower)
      after
        File.close(io)
      end
    else
      _ -> nil
    end
  end

  @doc "Moves `from` to `to`, creating `to`'s folder. Never replaces a file."
  def move(from, to) do
    with :ok <- File.mkdir_p(Path.dirname(to)) do
      case File.ln(from, to) do
        :ok -> File.rm(from)
        {:error, :eexist} -> {:error, {:exists, to}}
        {:error, reason} when reason in [:exdev, :eperm, :enotsup, :emlink] -> copy_move(from, to)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp copy_move(from, to) do
    tmp = Path.join(Path.dirname(to), ".#{Path.basename(to)}.part")

    with false <- File.exists?(to),
         {:ok, _} <- File.copy(from, tmp),
         true <- File.stat!(tmp).size == File.stat!(from).size || {:error, :short_copy},
         false <- File.exists?(to),
         :ok <- File.rename(tmp, to) do
      File.rm(from)
    else
      true ->
        File.rm(tmp)
        {:error, {:exists, to}}

      error ->
        File.rm(tmp)
        error
    end
  end

  @doc """
  Moves `path` into the trash, keeping its place under `root`:
  `<trash>/<timestamp> <label>/<path relative to root>`.
  """
  def trash(path, root, label) do
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y-%m-%d %H%M%S")

    dest =
      Path.join([Cinema.Paths.trash_dir(), "#{stamp} #{label}", Path.relative_to(path, root)])

    if File.dir?(path), do: move_dir(path, dest), else: move(path, dest)
  end

  @doc "Moves a file or a folder, never replacing anything."
  def move_any(from, to), do: if(File.dir?(from), do: move_dir(from, to), else: move(from, to))

  @doc """
  A path in `dir` for `name` that nothing uses yet: `name` itself, else
  `name (2)`, `name (3)`… before its extension.
  """
  def free_path(dir, name) do
    {base, ext} = {Path.rootname(name), Path.extname(name)}

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> Path.join(dir, name)
      n -> Path.join(dir, "#{base} (#{n})#{ext}")
    end)
    |> Enum.find(&(not File.exists?(&1)))
  end

  defp move_dir(from, to) do
    cond do
      File.exists?(to) -> {:error, {:exists, to}}
      true -> with :ok <- File.mkdir_p(Path.dirname(to)), do: File.rename(from, to)
    end
  end

  @doc """
  The bytes the files under `path` take (or `path`'s own size when it's a
  file); 0 when it doesn't exist. Symbolic links aren't followed, so nothing
  outside `path` is counted.
  """
  def usage(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} ->
        size

      {:ok, %File.Stat{type: :directory}} ->
        case File.ls(path) do
          {:ok, names} -> names |> Enum.map(&usage(Path.join(path, &1))) |> Enum.sum()
          {:error, _} -> 0
        end

      _ ->
        0
    end
  end

  @doc """
  Removes `dir` and then each parent while they're empty, stopping at
  `stop` (which is never removed).
  """
  def remove_empty_dirs(dir, stop) do
    dir = Path.expand(dir)
    stop = Path.expand(stop)

    if dir != stop and String.starts_with?(dir, stop <> "/") and File.rmdir(dir) == :ok,
      do: remove_empty_dirs(Path.dirname(dir), stop),
      else: :ok
  end
end
