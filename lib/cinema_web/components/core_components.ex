defmodule CinemaWeb.CoreComponents do
  @moduledoc "Small building blocks shared by every page."
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc "A flash message; click to dismiss."
  attr :flash, :map, default: %{}
  attr :kind, :atom, values: [:info, :error]

  def flash(assigns) do
    ~H"""
    <div
      :if={msg = Phoenix.Flash.get(@flash, @kind)}
      id={"flash-#{@kind}"}
      role="alert"
      class={["flash", @kind == :error && "flash--error"]}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> JS.hide(to: "#flash-#{@kind}")}
    >
      <p>{msg}</p>
    </div>
    """
  end
end
