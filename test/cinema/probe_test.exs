defmodule Cinema.ProbeTest do
  use ExUnit.Case, async: true

  alias Cinema.Probe

  defp summary(tags), do: Probe.summarize(%{"streams" => [], "format" => %{"tags" => tags}})

  test "the title stored in the file, whatever its tag's case" do
    assert summary(%{"title" => " The Price of Justice "}).title == "The Price of Justice"
    assert summary(%{"TITLE" => "Ariana"}).title == "Ariana"
    assert summary(%{"title" => "  "}).title == nil
    assert summary(%{"ENCODER" => "Lavf"}).title == nil
    assert Probe.summarize(%{"streams" => []}).title == nil
  end
end
