defmodule Cinema.Metadata.TMDB do
  @moduledoc """
  The TMDB API over HTTP, used only through `Cinema.Metadata`. Returns raw
  response bodies so they're stored exactly as received.

  Authenticates with `TMDB_TOKEN` (an API Read Access Token). Rate limits
  and server errors are retried, honouring Retry-After.
  """

  @api "https://api.themoviedb.org/3"
  @images "https://image.tmdb.org/t/p"

  def request(path, params) do
    with {:ok, token} <- token(),
         {:ok, response} <-
           Req.get(req(base_url: config(:base_url, @api), auth: {:bearer, token}),
             url: path,
             params: Map.to_list(params)
           ) do
      {:ok, response.status, response.body}
    end
  end

  def image(size, file_path) do
    case Req.get(req(base_url: config(:image_base_url, @images)), url: "/#{size}#{file_path}") do
      {:ok, %{status: 200, body: body} = response} ->
        {:ok, body, response |> Req.Response.get_header("content-type") |> List.first()}

      {:ok, %{status: status}} ->
        {:error, {:http, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp req(options) do
    Req.new(
      [decode_body: false, retry: :transient, max_retries: 4, receive_timeout: 30_000] ++ options
    )
    |> Req.merge(config(:req, []))
  end

  defp token do
    case config(:token, nil) || Cinema.Env.get(:tmdb_token) do
      nil -> {:error, :no_token}
      token -> {:ok, token}
    end
  end

  defp config(key, default),
    do: Application.get_env(:cinema, __MODULE__, []) |> Keyword.get(key, default)
end
