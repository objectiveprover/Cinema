defmodule Cinema.Metadata do
  @moduledoc """
  The one way Cinema gets data from outside.

  Every request is looked up in `metadata.db` first; only when it has never
  been made is the API called, and its response is stored before it's
  returned. So a title imported again, a page reopened or a new feature
  reading old data never touches the network. `force: true` (Fix match,
  Refresh metadata) asks the API again and replaces what's stored;
  `refetch_if:` does so only when the stored answer is one worth asking
  again (a typed search that found nothing).

  Images work the same way, as files in `metadata/images/<size>/`.
  """
  alias Cinema.{MetaRepo, Paths}
  alias Cinema.Metadata.{ApiResponse, Image}

  @adapters %{"tmdb" => Cinema.Metadata.TMDB, "opensubtitles" => Cinema.Metadata.OpenSubtitles}

  @type result :: {:ok, term} | {:error, :not_found | :no_token | term}

  @doc """
  The response to `path` with `params` from `source`, stored or fetched.
  `refetch_if: fun` asks the API again when `fun` is true for the stored
  result (a search that found nothing may find something now).
  """
  @spec get(String.t(), String.t(), map, keyword) :: result
  def get(source, path, params \\ %{}, opts \\ []) do
    params = normalize(params)
    key = key(source, path, params)
    refetch? = opts[:refetch_if] || fn _ -> false end

    with %ApiResponse{} = row <- !opts[:force] && MetaRepo.get_by(ApiResponse, key: key),
         result = decode(row),
         false <- refetch?.(result) do
      result
    else
      _ -> fetch(source, path, params, key)
    end
  end

  @doc "Whether a response is already stored (no network)."
  def stored?(source, path, params \\ %{}),
    do: MetaRepo.exists?(ApiResponse.by_key(key(source, path, normalize(params))))

  @doc "A stored response only; never calls the API."
  def stored(source, path, params \\ %{}) do
    case MetaRepo.get_by(ApiResponse, key: key(source, path, normalize(params))) do
      nil -> {:error, :not_stored}
      row -> decode(row)
    end
  end

  defp normalize(params),
    do:
      params
      |> Enum.reject(fn {_, v} -> is_nil(v) end)
      |> Map.new(fn {k, v} -> {to_string(k), to_string(v)} end)

  defp key(source, path, params),
    do: "#{source} #{path}?#{params |> Enum.sort() |> URI.encode_query()}"

  defp decode(%ApiResponse{status: 200, body: body}), do: {:ok, JSON.decode!(body)}
  defp decode(%ApiResponse{status: 404}), do: {:error, :not_found}

  defp fetch(source, path, params, key) do
    case Map.fetch!(@adapters, source).request(path, params) do
      {:ok, status, body} when status in [200, 404] ->
        store(%{source: source, key: key, path: path, params: params, status: status, body: body})

      {:ok, status, _body} ->
        {:error, {:http, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Stores a response from a request that isn't a lookup (a POST), so every
  answer an API gave is kept.
  """
  def record(source, path, params, status, body) do
    params = normalize(params)

    store(%{
      source: source,
      key: key(source, path, params) <> " #{System.unique_integer([:positive])}",
      path: path,
      params: params,
      status: status,
      body: body
    })
  end

  defp store(attrs) do
    row = struct(ApiResponse, Map.put(attrs, :fetched_at, now()))

    MetaRepo.insert!(row,
      on_conflict: {:replace, [:status, :body, :fetched_at]},
      conflict_target: :key
    )

    decode(row)
  end

  @doc """
  An image file at `size`, downloaded once. Returns its absolute path.
  """
  @spec image(String.t(), String.t()) :: {:ok, Path.t()} | {:error, term}
  def image("/" <> _ = file_path, size) do
    path = image_path(file_path, size)

    if File.exists?(path) do
      {:ok, path}
    else
      with {:ok, bytes, content_type} <- Cinema.Metadata.TMDB.image(size, file_path),
           :ok <- write_atomic(path, bytes) do
        MetaRepo.insert!(
          %Image{
            file_path: file_path,
            size: size,
            bytes: byte_size(bytes),
            content_type: content_type,
            fetched_at: now()
          },
          on_conflict: :replace_all,
          conflict_target: [:file_path, :size]
        )

        {:ok, path}
      end
    end
  end

  def image(_file_path, _size), do: {:error, :bad_path}

  def image_path(file_path, size),
    do: Path.join([Paths.images_dir(), size, String.trim_leading(file_path, "/")])

  defp write_atomic(path, bytes) do
    tmp = path <> ".part"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, bytes),
         do: File.rename(tmp, path)
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
