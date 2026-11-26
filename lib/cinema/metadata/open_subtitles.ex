defmodule Cinema.Metadata.OpenSubtitles do
  @moduledoc """
  The OpenSubtitles.com REST API over HTTP, used through `Cinema.Metadata`
  for searches and by `Cinema.OpenSubtitles` for downloads.
  Authenticates with `OPENSUBTITLES_API_KEY`; downloads also need the
  account in `OPENSUBTITLES_USERNAME` and `OPENSUBTITLES_PASSWORD`.
  """

  @api "https://api.opensubtitles.com/api/v1"

  def request(path, params) do
    with {:ok, key} <- api_key(),
         {:ok, response} <- Req.get(req(key), url: path, params: Map.to_list(params)) do
      {:ok, response.status, response.body}
    end
  end

  @doc "POSTs JSON; returns `{:ok, status, raw_body}`."
  def post(path, body, token \\ nil) do
    with {:ok, key} <- api_key() do
      headers = if token, do: [authorization: "Bearer #{token}"], else: []

      case Req.post(req(key),
             url: path,
             body: JSON.encode!(body),
             headers: [{"content-type", "application/json"} | headers]
           ) do
        {:ok, response} -> {:ok, response.status, response.body}
        error -> error
      end
    end
  end

  @doc "GETs a download link (an absolute URL); returns the file's bytes."
  def fetch(url) do
    case Req.get(Req.merge(Req.new(retry: :transient, max_retries: 3), config(:req, [])),
           url: url,
           decode_body: false
         ) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: status}} -> {:error, {:http, status}}
      error -> error
    end
  end

  defp req(key) do
    Req.new(
      base_url: config(:base_url, @api),
      decode_body: false,
      retry: :transient,
      max_retries: 3,
      headers: [{"api-key", key}, {"user-agent", "Cinema v#{Application.spec(:cinema, :vsn)}"}]
    )
    |> Req.merge(config(:req, []))
  end

  defp api_key do
    case config(:api_key, nil) || Cinema.Env.get(:opensubtitles_api_key) do
      nil -> {:error, :no_key}
      key -> {:ok, key}
    end
  end

  def credentials do
    case {config(:username, nil) || Cinema.Env.get(:opensubtitles_username),
          config(:password, nil) || Cinema.Env.get(:opensubtitles_password)} do
      {user, pass} when is_binary(user) and is_binary(pass) -> {:ok, user, pass}
      _ -> {:error, :no_account}
    end
  end

  defp config(key, default),
    do: Application.get_env(:cinema, __MODULE__, []) |> Keyword.get(key, default)
end
