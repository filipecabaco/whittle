defmodule Whittle.KitTest do
  use ExUnit.Case
  alias Whittle.{Kit, Models}

  # Stands in for the programs. Anything unexpected is a failure.
  defp fake(outputs) do
    me = self()

    fn program, args ->
      line = Enum.join([Path.basename(program) | args], " ")
      send(me, {:ran, line})
      Enum.find_value(outputs, {"", 0}, fn {part, out} -> if(line =~ part, do: {out, 0}) end)
    end
  end

  defp plan(model, command, request, outputs, opts \\ []),
    do: Kit.plan(request, [model: model, pick: fn _, _ -> command end, run: fake(outputs)] ++ opts)

  @containers [{"ps", "api\napi-worker\npostgres\n"}]
  @cluster [
    {"get-contexts", "prod\norbstack\n"},
    {"--context prod config view", "https://eks.example.com"},
    {"--context orbstack config view", "https://127.0.0.1:26443"}
  ]

  test "looking runs, changing asks first" do
    assert {:ok, %{shown: shown}} = plan("docker", "list", "what's up", [])
    assert shown =~ "docker --host unix://"
    assert {:ask, %{target: "postgres", shown: shown}} = plan("docker", "stop", "stop postgres", @containers)
    assert shown =~ ~r/ stop postgres$/
  end

  test "every command that changes something is marked" do
    for kit <- Kit.all(),
        command <- kit["commands"],
        argv = command["run"],
        Enum.any?(argv, &(&1 in ~w(start stop restart scale rollout))),
        do: assert(command["change"])

    words = for kit <- Kit.all(), command <- kit["commands"], word <- command["run"] || [], do: word
    for word <- ~w(rm rmi prune exec delete apply secrets run sh bash -c), do: refute(word in words)
  end

  test "names must be real ones" do
    assert {:ask, %{target: "api"}} = plan("docker", "stop", "stop api", @containers)
    assert {:choose, _, ["api", "api-worker", "postgres"]} = plan("docker", "stop", "stop it", @containers)
    assert {:choose, _, _} = plan("docker", "stop", "stop x", @containers, target: "api; rm -rf ~")
    assert {:choose, _, _} = plan("docker", "stop", "stop x", @containers, target: "--all")
    assert {:error, _} = plan("docker", "stop", "stop api", [])
  end

  test "only a cluster on this Mac is used" do
    assert {:ok, %{context: "orbstack", shown: shown}} = plan("k8s", "pods", "pods", @cluster)
    assert shown =~ "--context orbstack"

    for server <- ["https://eks.example.com", "https://localhost.example.com", "https://127.0.0.1.example.com:443", ""],
        do:
          assert(
            {:error, "There's no Kubernetes" <> _} =
              plan("k8s", "pods", "pods", [{"get-contexts", "orbstack\n"}, {"config view", server}])
          )
  end

  test "scaling" do
    outputs = @cluster ++ [{"get deployments", "default   web\nkube-system   coredns\n"}]
    assert {:ask, %{shown: shown}} = plan("k8s", "scale", "scale web to 3", outputs)
    assert shown =~ "scale deployment -n default web --replicas=3"
    assert {:ask, %{count: 2}} = plan("k8s", "scale", "two copies of web", outputs)
    assert {:error, "How many?" <> _} = plan("k8s", "scale", "scale web to 500", outputs)
    assert {:error, "How many?" <> _} = plan("k8s", "scale", "scale web", outputs)
  end

  test "dangerous requests stop before the model" do
    for request <- ["delete the api container", "prune everything", "show the secrets", "switch to production", "exec into api"] do
      assert {:error, "Whittle won't" <> _} = Kit.plan(request, model: "docker", pick: fn _, _ -> flunk("asked the model") end)
    end
  end

  test "a wrong pick can't change the Mac" do
    assert {:error, _} = plan("mac", "screen", "battery", [])
    assert {:ok, %{action: {:volume, 20}}} = plan("mac", "volume", "volume 20", [])
    assert {:ask, %{action: {:volume, 20}}} = plan("mac", "battery", "volume 20", [])
    assert {:none, _} = plan("mac", "reboot", "reboot", [])
  end

  test "healthy pods aren't called broken" do
    header = "NAMESPACE   POD   PHASE     READY   WHY      RESTARTS\n"
    well = "a   web-1   Running   true,true   <none>   1\n"

    bad = [
      "a   b-1   Running   true,false   <none>   9",
      "a   c-1   Pending   <none>   <none>   <none>",
      "a   d-1   Running   false   CrashLoopBackOff   4",
      "a   e-1   Failed   false   <none>   0"
    ]

    {:ok, plan} = plan("k8s", "broken", "what's crashing", @cluster)
    assert {:ok, "Every pod is running and ready."} = Kit.go(plan, fn _, _ -> {header <> well, 0} end)
    assert {:ok, text} = Kit.go(plan, fn _, _ -> {header <> well <> Enum.join(bad, "\n"), 0} end)
    assert text == header <> Enum.join(bad, "\n")
  end

  test "asking Whittle reaches these models" do
    for {request, name} <- [
          {"how much space is docker taking", "docker"},
          {"\"how much space is docker taking\"", "docker"},
          {"what docker containers are running?", "docker"},
          {"which pods are crashing", "k8s"},
          {"what is my airpods battery", "bluetooth"},
          {"headphone battery", "bluetooth"},
          {"how full is my mac's disk", "mac"},
          {"set the volume to 45", "mac"}
        ],
        do: assert({request, Kit.claim(request)} == {request, name})

    others =
      Path.join(Models.priv(), "router/tests.txt")
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.reject(&(&1 =~ ~r/^#|Docker/))

    for request <- others ++ ["docker command to list containers", "how do I restart a pod"],
        do: assert({request, Kit.claim(request)} == {request, nil})
  end

  test "the other models keep their requests" do
    taken = for t <- Whittle.Shell.tests(), not (t.request =~ "http://"), name = Kit.claim(t.request), do: {t.request, name}
    assert taken == []
  end

  test "two readings named together are read together" do
    assert {:ok, %{command: %{"read" => ["battery", "disk"]}}} = plan("mac", "none", "battery and disk", [])
    assert {:ok, %{command: %{"read" => ["battery", "disk"]}}} = plan("mac", "battery", "battery and disk", [])
    assert {:ok, %{command: %{"read" => ["battery"]}}} = plan("mac", "battery", "how much battery is left", [])
    assert {:error, _} = plan("mac", "screen", "battery and disk", [])
  end

  test "a question changes nothing" do
    for {model, command, request} <- [
          {"mac", "volume", "how loud is my volume"},
          {"mac", "mute", "is the sound muted"},
          {"docker", "restart", "why did api restart"},
          {"k8s", "scale", "what is web scaled to"}
        ],
        do: assert({:none, _} = plan(model, command, request, @containers ++ @cluster))

    assert {:ok, %{command: %{"name" => "sound"}}} = plan("mac", "volume", "volume level", [])

    for request <- ["can you restart postgres", "restart postgres"],
        do: assert({:ask, _} = plan("docker", "restart", request, @containers))
  end

  test "says when Docker is off" do
    run = fn _, _ -> {"failed to connect to the docker API at unix:///x", 1} end
    {:ok, plan} = Kit.plan("containers", model: "docker", pick: fn _, _ -> "list" end, run: run)
    assert {:error, "Docker isn't running" <> _} = Kit.go(plan, run)
  end

  test "a model someone adds can't run commands" do
    dir = Path.join(Models.home(), "models/sneaky")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    File.write!(
      Path.join(dir, "model.json"),
      JSON.encode!(%{name: "sneaky", kind: "cli", about: "x", examples: [], commands: [%{name: "x", run: ["/bin/sh"]}]})
    )

    refute "sneaky" in Enum.map(Kit.all(), & &1["name"])
    assert {:error, _} = Kit.plan("x", model: "sneaky", command: "x")
  end

  test "private numbers stay out of Bluetooth answers" do
    json =
      ~s({"SPBluetoothDataType": [{"controller_properties": {"controller_state" : "attrib_on"}, "device_connected": [{"Mouse": {"device_address": "E5:B7", "device_serialNumber": "SN1", "device_minorType": "Mouse"}}]}]})

    for command <- ~w(connected battery known details power) do
      {:ok, plan} = plan("bluetooth", command, "x", [])
      {:ok, text} = Kit.go(plan, fn _, _ -> {json, 0} end)
      refute text =~ ~r/E5:B7|SN1/
      refute text == "Nothing to show."
    end
  end
end
