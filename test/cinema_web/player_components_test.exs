defmodule CinemaWeb.PlayerComponentsTest do
  use ExUnit.Case, async: true

  alias Cinema.Catalog.MediaFile
  alias CinemaWeb.PlayerComponents

  @parts [
    %MediaFile{id: 1, duration: 600.0},
    %MediaFile{id: 2, duration: 300.0},
    %MediaFile{id: 3, duration: 900.0}
  ]
  @version %MediaFile{id: 1, duration: 600.0, parts: @parts}

  test "a position in a video in parts is a part and the seconds into it" do
    assert %{index: 0, start: 10.0, offset: +0.0, total: 1800.0, last: false} =
             PlayerComponents.part_at(@version, 10.0)

    assert %{index: 1, start: +0.0, offset: 600.0} = PlayerComponents.part_at(@version, 600.0)

    assert %{index: 2, start: 100.0, offset: 900.0, last: true} =
             PlayerComponents.part_at(@version, 1000.0)

    # Past the end: the last part.
    assert %{index: 2, start: 1100.0} = PlayerComponents.part_at(@version, 2000.0)
  end

  test "a whole file is one part, with no offset or total" do
    file = %MediaFile{id: 9, duration: 50.0}

    assert %{index: 0, count: 1, start: 20.0, offset: +0.0, total: nil, last: true} =
             PlayerComponents.part_at(file, 20.0)

    assert PlayerComponents.part_label(PlayerComponents.part_at(file, 0.0)) == nil

    assert PlayerComponents.part_label(PlayerComponents.part_info(@version, 1, 0.0)) ==
             "Part 2 of 3"
  end
end
