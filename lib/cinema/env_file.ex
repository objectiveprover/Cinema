defmodule Cinema.EnvFile do
  @moduledoc """
  Keeps an installed env file in step with `.env.example`, for `make install`.

  Existing lines and values are never changed by `update`; `replace` starts
  over from the example but keeps the value of every variable still in it.
  Files are rewritten atomically at mode 600. Only variable names are ever
  reported, never values.
  """

  @var ~r/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=/

  @doc "The variable names a file's text defines, in order."
  def names(text), do: text |> lines() |> Enum.flat_map(&var_name/1)

  defp lines(text), do: String.split(text, "\n")

  defp var_name(line) do
    case Regex.run(@var, line) do
      [_, name] -> [name]
      nil -> []
    end
  end

  @doc "Names in `example` that `current` doesn't define."
  def missing(example, current), do: names(example) -- names(current)

  @doc """
  `current` with every missing variable appended, each with an empty value
  and the comment lines that precede it in `example` (pure).
  """
  def update(example, current) do
    case missing(example, current) do
      [] ->
        current

      missing ->
        blocks = example |> blocks() |> Map.take(missing)
        additions = Enum.map_join(missing, "\n", &Map.fetch!(blocks, &1))

        base =
          if current == "" or String.ends_with?(current, "\n"), do: current, else: current <> "\n"

        base <> "\n" <> additions <> "\n"
    end
  end

  # Each variable's comment block plus `NAME=`, keyed by name.
  defp blocks(example) do
    example
    |> lines()
    |> Enum.reduce({[], %{}}, fn line, {comments, acc} ->
      case var_name(line) do
        [name] ->
          {[], Map.put(acc, name, Enum.join(Enum.reverse(comments, [name <> "="]), "\n"))}

        [] ->
          {if(String.starts_with?(String.trim(line), "#"), do: [line | comments], else: []), acc}
      end
    end)
    |> elem(1)
  end

  @doc """
  `example`, with each variable line replaced by the matching line of
  `current` when `current` defines that variable (pure).
  """
  def replace(example, current) do
    existing =
      current |> lines() |> Enum.flat_map(&for name <- var_name(&1), do: {name, &1}) |> Map.new()

    example
    |> lines()
    |> Enum.map_join("\n", fn line ->
      case var_name(line) do
        [name] -> Map.get(existing, name, line)
        [] -> line
      end
    end)
  end

  @doc "Writes `text` to `path` atomically at mode 600."
  def write(path, text) do
    tmp = path <> ".tmp"

    with :ok <- File.write(tmp, ""),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.write(tmp, text),
         :ok <- File.rename(tmp, path) do
      :ok
    end
  end
end
