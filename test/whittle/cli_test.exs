defmodule Whittle.CLITest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.CLI

  # The requests in the README, and the model each is for.
  @examples [
    {"what time is 3pm in tokyo in lisbon", "timezone"},
    {"what time is it in tokyo", "timezone"},
    {"name and age as json from: Ana is 30", "to-json"},
    {"which docker containers are running", "docker"}
  ]

  setup do
    Whittle.TestEnv.home("cli")
    :ok
  end

  test "run and route agree on the README's examples" do
    for {request, model} <- @examples do
      routed = capture_io(fn -> capture_io(:stderr, fn -> CLI.main(["route", request]) end) end)
      assert String.trim(routed) == model
      assert CLI.run_model(request, sort: fn r -> flunk("#{r} is plain, so nothing need sort it") end) == model
    end
  end

  test "--model still says which" do
    assert CLI.run_model("name and age as json from: Ana is 30", model: "shell-helper") == "shell-helper"
  end
end
