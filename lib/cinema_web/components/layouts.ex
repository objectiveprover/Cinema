defmodule CinemaWeb.Layouts do
  @moduledoc "The root document and the page frame with the navigation."
  use CinemaWeb, :html

  embed_templates "layouts/*"

  @doc """
  The page frame: a box drawn in one hairline, the navigation as its first
  band (the wordmark, the libraries, Config boxed at the far end), then
  the page's own bands, each divided from the next by a line.
  """
  attr :flash, :map, required: true
  attr :nav, :map, required: true, doc: "libraries and the current path, from CinemaWeb.Nav"
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div class="page">
      <div class="frame">
        <header class="nav">
          <a href={~p"/"} class="nav__mark" aria-current={@nav.path == "/" && "page"}>Cinema</a>
          <ul :if={@nav.libraries != []} class="nav__libraries">
            <li :for={library <- @nav.libraries} phx-no-format><.link navigate={library.href} aria-current={@nav.path == library.href && "page"}>{library.name}</.link></li>
          </ul>
          <.link
            navigate={~p"/config"}
            class="button go nav__end"
            aria-current={String.starts_with?(@nav.path, "/config") && "page"}
          >Config</.link>
        </header>
        <main>
          {render_slot(@inner_block)}
        </main>
      </div>
    </div>
    <.flash kind={:info} flash={@flash} />
    <.flash kind={:error} flash={@flash} />
    """
  end
end
