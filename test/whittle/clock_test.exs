defmodule Whittle.ClockTest do
  use ExUnit.Case
  alias Whittle.{Clock, Kit}

  setup do: {:ok, dir: Whittle.TestEnv.home("clock")}

  # The Mac's own date, with the time stopped at noon in Lisbon on Friday 11 December 2026.
  defp run("/usr/bin/readlink", _), do: {"/var/db/timezone/zoneinfo/Europe/Lisbon\n", 0}
  defp run("/bin/date", ["+%s"]), do: {"1796990400\n", 0}
  defp run({program, env}, args), do: System.cmd(program, args, env: env, stderr_to_stdout: true)
  defp run(program, args), do: System.cmd(program, args, stderr_to_stdout: true)

  defp ask(request) do
    case Kit.plan(request, model: "timezone", run: &run/2, pick: fn _, _ -> "none" end) do
      {:ok, plan} ->
        {:ok, out} = Kit.go(plan, &run/2)
        {plan.command["name"], for(line <- String.split(out, "\n"), do: line |> String.split("\t") |> List.to_tuple())}

      other ->
        other
    end
  end

  test "knows places" do
    for {request, names} <- [
          {"time in tokyo and New York", ["Tokyo", "New York"]},
          {"what time is it in sf", ["SF"]},
          {"time in LA", ["LA"]},
          {"que horas são la", []},
          {"how's it going, pt. 2", []},
          {"see paris.txt", []},
          {"salt lake city time", ["Salt Lake City"]}
        ],
        do: assert({request, request |> Clock.places() |> Enum.map(&elem(&1, 0))} == {request, names})
  end

  @tag :macos
  test "tells the time" do
    assert {"now", [{"San Francisco", "04:00, Fri 11 Dec"}, {"Here", "12:00, Fri 11 Dec"}]} =
             ask("what time is it in san francisco")

    assert {"now", [{"Tokyo", "21:00" <> _}, {"NYC", "07:00" <> _}, _]} = ask("time in tokyo and nyc")
    # With nowhere named, it's the time here.
    assert {:ok, data} = Clock.plan("now", "what time is it", nil, &run/2)
    assert {:ok, "Here\t12:00, Fri 11 Dec"} = Clock.go("now", data, &run/2)
  end

  @tag :macos
  test "converts a time" do
    for {request, want} <- [
          {"3pm in tokyo", [{"Tokyo", "15:00, Fri 11 Dec"}, {"Here", "06:00, Fri 11 Dec"}]},
          {"3pm here in tokyo", [{"Here", "15:00, Fri 11 Dec"}, {"Tokyo", "00:00, Sat 12 Dec"}]},
          {"3pm london in new york",
           [{"London", "15:00, Fri 11 Dec"}, {"New York", "10:00, Fri 11 Dec"}, {"Here", "15:00, Fri 11 Dec"}]},
          {"if it's 9:30 am in berlin what is it here", [{"Berlin", "09:30, Fri 11 Dec"}, {"Here", "08:30, Fri 11 Dec"}]},
          {"noon tomorrow in delhi", [{"Delhi", "12:00, Sat 12 Dec"}, {"Here", "06:30, Sat 12 Dec"}]},
          {"what's 10am monday in seattle", [{"Seattle", "10:00, Mon 14 Dec"}, {"Here", "18:00, Mon 14 Dec"}]}
        ],
        do: assert({request, ask(request)} == {request, {"convert", want}})
  end

  # Its model that reads requests is off until it scores well enough, so it isn't asked.
  test "a place it doesn't know isn't guessed" do
    me = self()

    read = fn _, input ->
      send(me, {:read, input})
      {:ok, %{"places" => ["Asia/Tokyo"]}}
    end

    for request <- ["time in narnia", "5pm in the bay area in london"] do
      assert {:error, "Whittle doesn't know that place" <> _} =
               Kit.plan(request, model: "timezone", run: &run/2, pick: fn _, _ -> "now" end, read: read)
    end

    refute_received {:read, _}
  end

  @tag :macos
  test "tells places apart" do
    assert {"difference", [{"Tokyo", "9 hours ahead of here"}]} = ask("how far ahead is tokyo")
    assert {"difference", [{"India", "5 hours 30 minutes ahead of here"}]} = ask("time difference with india")
    assert {"difference", [{"Denver", "8 hours behind Berlin"}]} = ask("hours between denver and berlin")
    assert {"difference", [{"London", "The same time as here"}]} = ask("time difference with london")
  end

  @tag :macos
  test "finds a time to meet" do
    assert {"meet", [{"New York", "9:00 to 13:00"}, {"Here", "14:00 to 18:00"}]} = ask("when can I meet someone in new york")

    assert {"meet", [{"Seattle", "9:00 to 10:00"}, {"Here", "17:00 to 18:00"}]} = ask("working hours overlap with seattle")

    assert {"meet", [{"Working hours", "Never all at once" <> _}, {"Tokyo", "16:00 to 22:00"}, {"Here", "7:00 to 13:00"}]} =
             ask("meeting with tokyo")

    assert {"meet", [_, {"Los Angeles", "12:00 to 14:00"}, {"Sydney", "7:00 to 9:00"}, {"Here", "20:00 to 22:00"}]} =
             ask("meeting with los angeles and sydney")
  end

  test "keeps places, once asked" do
    assert {:error, "No places yet" <> _} = ask("world clock")
    assert {:ask, plan} = ask("keep track of the time in tokyo and paris")
    assert Kit.shown(plan) == "Keep track of the time in Tokyo and Paris."
    Kit.go(plan, &run/2)
    assert {"places", [{"Tokyo", _}, {"Paris", _}, {"Here", _}]} = ask("world clock")
    {:ask, plan} = ask("stop tracking paris")
    Kit.go(plan, &run/2)
    assert {"places", [{"Tokyo", _}, {"Here", _}]} = ask("my timezones")
  end

  test "the right model is asked" do
    for {request, name} <- [
          {"what time is it in san francisco", "timezone"},
          {"3pm in tokyo", "timezone"},
          {"world clock", "timezone"},
          {"how long has my mac been on", "mac"},
          {"which docker containers are in paris", "docker"}
        ],
        do: assert({request, Kit.claim(request)} == {request, name})
  end
end
