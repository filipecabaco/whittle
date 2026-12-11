defmodule Whittle.ActionsTest do
  use ExUnit.Case
  alias Whittle.{Actions, Models}

  test "understands what it can do" do
    for {request, action} <- [
          {"set the volume to 30", {:volume, 30}},
          {"volume 30%", {:volume, 30}},
          {"turn the volume up", {:volume_by, 10}},
          {"make it quieter", {:volume_by, -10}},
          {"mute", {:mute, true}},
          {"unmute the sound", {:mute, false}},
          {"keep my Mac awake for an hour", {:awake, 60}},
          {"keep awake for 2 hours", {:awake, 120}},
          {"stay awake 45 min", {:awake, 45}},
          {"don't sleep for half an hour", {:awake, 30}},
          {"don't let the laptop sleep for 30 minutes", {:awake, 30}},
          {"don’t let it sleep", {:awake, 60}},
          {"lower the volume a little", {:volume_by, -10}},
          {"raise the volume", {:volume_by, 10}},
          {"keep the screen awake", {:awake, 60}},
          {"stop keeping it awake", :sleep_normally},
          {"let it sleep", :sleep_normally},
          {"turn the screen off", :screen_off}
        ],
        do: assert({request, Actions.parse(request)} == {request, {:ok, action}})
  end

  test "does nothing when it isn't sure" do
    for request <- [
          "don't turn the screen off",
          "do not mute",
          "volume 300",
          "volume",
          "keep awake for 90 hours",
          "keep awake for 0 minutes",
          "mute and turn the screen off",
          "delete my downloads",
          "shut down",
          "turn off the firewall",
          ""
        ],
        do: assert(match?({:error, _}, Actions.parse(request)), request)
  end

  test "changes the volume within bounds" do
    cmd = fn _, ["-e", script] ->
      send(self(), script)
      {"output volume:95, output muted:false", 0}
    end

    assert {:ok, "Volume 100%."} = Actions.run({:volume_by, 10}, cmd)
    assert_received "set volume output volume 100"
  end

  test "only stops what it started" do
    File.mkdir_p!(Models.home())
    on_exit(fn -> File.rm(Path.join(Models.home(), "awake.json")) end)
    me = self()

    cmd = fn program, args ->
      send(me, {program, args})
      {if(program == "/usr/bin/perl", do: "4242", else: "/some/other/program\n"), 0}
    end

    assert {:ok, "Staying awake for an hour."} = Actions.run({:awake, 60}, cmd)
    assert {:error, _} = Actions.run(:sleep_normally, cmd)
    refute_received {"/bin/kill", _}

    Actions.run({:awake, 60}, cmd)

    same = fn program, args ->
      if(program == "/bin/ps", do: {"/usr/bin/caffeinate -di -t 3600\n", 0}, else: cmd.(program, args))
    end

    assert {:ok, _} = Actions.run(:sleep_normally, same)
    assert_received {"/bin/kill", ["4242"]}
  end
end
