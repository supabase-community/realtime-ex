defmodule Supabase.Realtime.Channel.Store do
  @moduledoc """
  ETS-based storage for Realtime channels.

  This module provides a centralized store for channel data that can be
  accessed by both the Connection and Registry modules, eliminating the
  need for manual state management in each component.
  """

  use GenServer

  alias Supabase.Realtime.Channel

  # Client API

  @doc """
  Starts the channel store.

  ## Options

  * `:name` - Optional registration name
  """
  def start_link(opts \\ []) do
    name = opts[:name] || __MODULE__
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Inserts a new channel into the store.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to insert
  """
  def insert(store \\ __MODULE__, %Channel{} = channel) do
    GenServer.call(store, {:insert, channel})
  end

  @doc """
  Updates an existing channel in the store.

  ## Parameters

  * `store` - The store process
  * `channel` - The updated channel data
  """
  def update(store \\ __MODULE__, %Channel{} = channel) do
    GenServer.call(store, {:update, channel})
  end

  @doc """
  Updates the state of a channel.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to update
  * `state` - The new channel state
  """
  def update_state(store \\ __MODULE__, %Channel{} = channel, state) do
    GenServer.call(store, {:update_state, channel, state})
  end

  @doc """
  Updates the join reference of a channel.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to update
  * `join_ref` - The new join reference
  """
  def update_join_ref(store \\ __MODULE__, %Channel{} = channel, join_ref) do
    GenServer.call(store, {:update_join_ref, channel, join_ref})
  end

  @doc """
  Updates the leave reference of a channel.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to update
  * `leave_ref` - The new leave reference
  """
  def update_leave_ref(store \\ __MODULE__, %Channel{} = channel, leave_ref) do
    GenServer.call(store, {:update_leave_ref, channel, leave_ref})
  end

  @doc """
  Finds a channel by its leave reference.

  ## Parameters

  * `store` - The store process
  * `leave_ref` - The leave reference
  """
  def find_by_leave_ref(store \\ __MODULE__, leave_ref) when is_binary(leave_ref) do
    GenServer.call(store, {:find_by_leave_ref, leave_ref})
  end

  @doc """
  Adds a binding to a channel.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to update
  * `type` - The binding type
  * `filter` - The binding filter
  * `callback` - Optional callback function
  """
  def add_binding(store \\ __MODULE__, %Channel{} = channel, type, filter, callback \\ nil) do
    GenServer.call(store, {:add_binding, channel, type, filter, callback})
  end

  @doc """
  Removes a binding from a channel.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to update
  * `type` - The binding type
  * `filter` - The binding filter
  """
  def remove_binding(store \\ __MODULE__, %Channel{} = channel, type, filter) do
    GenServer.call(store, {:remove_binding, channel, type, filter})
  end

  @doc """
  Removes a channel from the store.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to remove
  """
  def remove(store \\ __MODULE__, %Channel{} = channel) do
    GenServer.call(store, {:remove, channel})
  end

  @doc """
  Finds a channel by its reference.

  ## Parameters

  * `store` - The store process
  * `ref` - The channel reference
  """
  def find_by_ref(store \\ __MODULE__, ref) when is_binary(ref) do
    GenServer.call(store, {:find_by_ref, ref})
  end

  @doc """
  Finds a channel by its topic.

  ## Parameters

  * `store` - The store process
  * `topic` - The channel topic
  """
  def find_by_topic(store \\ __MODULE__, topic) when is_binary(topic) do
    GenServer.call(store, {:find_by_topic, topic})
  end

  @doc """
  Finds a channel by its join reference.

  ## Parameters

  * `store` - The store process
  * `join_ref` - The join reference
  """
  def find_by_join_ref(store \\ __MODULE__, join_ref) when is_binary(join_ref) do
    GenServer.call(store, {:find_by_join_ref, join_ref})
  end

  @doc """
  Returns all channels in the store.

  ## Parameters

  * `store` - The store process
  """
  def all(store \\ __MODULE__) do
    GenServer.call(store, :all)
  end

  @doc """
  Finds all channels with a matching topic.

  ## Parameters

  * `store` - The store process
  * `topic` - The topic to match
  """
  def find_all_by_topic(store \\ __MODULE__, topic) when is_binary(topic) do
    GenServer.call(store, {:find_all_by_topic, topic})
  end

  @doc """
  Adds a pending acknowledgment to a channel.

  ## Parameters

  * `store` - The store process
  * `channel` - The channel to update
  * `ack_ref` - The acknowledgment reference
  * `caller` - The process that will receive the acknowledgment
  * `timer` - Timer reference owned by the caller (the Connection)
  """
  def add_pending_ack(store \\ __MODULE__, %Channel{} = channel, ack_ref, caller, timer) do
    GenServer.call(store, {:add_pending_ack, channel, ack_ref, caller, timer})
  end

  @doc """
  Handles when an acknowledgment is received from the server.

  ## Parameters

  * `store` - The store process
  * `ack_ref` - The acknowledgment reference
  """
  def handle_ack_received(store \\ __MODULE__, ack_ref) when is_binary(ack_ref) do
    GenServer.call(store, {:handle_ack_received, ack_ref})
  end

  @doc """
  Handles when an acknowledgment times out.

  ## Parameters

  * `store` - The store process
  * `ack_ref` - The acknowledgment reference
  """
  def handle_ack_timeout(store \\ __MODULE__, ack_ref) when is_binary(ack_ref) do
    GenServer.call(store, {:handle_ack_timeout, ack_ref})
  end

  # Server callbacks

  @impl true
  def init(_opts) do
    # Unnamed + protected: every access goes through this GenServer, so no
    # other process needs the name. A second client in the same VM can no
    # longer crash on :ets.new against a shared named table.
    table = :ets.new(:supabase_realtime_channels, [:set, :protected])
    {:ok, %{table: table}}
  end

  @impl true
  def handle_call({:insert, %Channel{} = channel}, _from, state) do
    put(state.table, channel)
    {:reply, {:ok, channel}, state}
  end

  @impl true
  def handle_call({:update, %Channel{} = channel}, _from, state) do
    put(state.table, channel)
    {:reply, {:ok, channel}, state}
  end

  @impl true
  def handle_call({:update_state, %Channel{} = channel, new_state}, _from, state) do
    updated_channel = Channel.update_state(channel, new_state)
    put(state.table, updated_channel)

    {:reply, {:ok, updated_channel}, state}
  end

  @impl true
  def handle_call({:update_join_ref, %Channel{} = channel, join_ref}, _from, state) do
    updated_channel = Channel.set_join_ref(channel, join_ref)
    put(state.table, updated_channel)

    {:reply, {:ok, updated_channel}, state}
  end

  @impl true
  def handle_call({:update_leave_ref, %Channel{} = channel, leave_ref}, _from, state) do
    updated_channel = Channel.set_leave_ref(channel, leave_ref)
    put(state.table, updated_channel)

    {:reply, {:ok, updated_channel}, state}
  end

  @impl true
  def handle_call({:add_binding, %Channel{} = channel, type, filter, callback}, _from, state) do
    updated_channel = Channel.add_binding(channel, type, filter, callback)
    put(state.table, updated_channel)

    {:reply, {:ok, updated_channel}, state}
  end

  @impl true
  def handle_call({:remove_binding, %Channel{} = channel, type, filter}, _from, state) do
    updated_channel = Channel.remove_binding(channel, type, filter)
    put(state.table, updated_channel)

    {:reply, {:ok, updated_channel}, state}
  end

  @impl true
  def handle_call({:remove, %Channel{} = channel}, _from, state) do
    for {_ack_ref, %{timer: timer}} <- channel.pending_acks, timer != nil do
      Process.cancel_timer(timer)
    end

    :ets.delete(state.table, channel.ref)

    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:find_by_ref, ref}, _from, state) do
    {:reply,
     case :ets.lookup(state.table, ref) do
       [{^ref, channel, _, _, _}] -> {:ok, channel}
       [] -> {:error, :not_found}
     end, state}
  end

  @impl true
  def handle_call({:find_by_topic, topic}, _from, state) do
    result = :ets.select(state.table, [{{:_, :"$1", topic, :_, :_}, [], [:"$1"]}])

    {:reply,
     case result do
       [channel | _] -> {:ok, channel}
       [] -> {:error, :not_found}
     end, state}
  end

  @impl true
  def handle_call({:find_by_join_ref, join_ref}, _from, state) do
    result = :ets.select(state.table, [{{:_, :"$1", :_, join_ref, :_}, [], [:"$1"]}])

    {:reply,
     case result do
       [channel | _] -> {:ok, channel}
       [] -> {:error, :not_found}
     end, state}
  end

  @impl true
  def handle_call({:find_by_leave_ref, leave_ref}, _from, state) do
    result = :ets.select(state.table, [{{:_, :"$1", :_, :_, leave_ref}, [], [:"$1"]}])

    {:reply,
     case result do
       [channel | _] -> {:ok, channel}
       [] -> {:error, :not_found}
     end, state}
  end

  @impl true
  def handle_call(:all, _from, state) do
    channels = :ets.select(state.table, [{{:_, :"$1", :_, :_, :_}, [], [:"$1"]}])
    {:reply, channels, state}
  end

  @impl true
  def handle_call({:find_all_by_topic, topic}, _from, state) do
    channels = :ets.select(state.table, [{{:_, :"$1", topic, :_, :_}, [], [:"$1"]}])
    {:reply, channels, state}
  end

  @impl true
  def handle_call({:add_pending_ack, %Channel{} = channel, ack_ref, caller, timer}, _from, state) do
    updated_channel = Channel.add_pending_ack(channel, ack_ref, caller, timer)
    put(state.table, updated_channel)

    {:reply, {:ok, updated_channel}, state}
  end

  @impl true
  def handle_call({:handle_ack_received, ack_ref}, _from, state) do
    # Find the channel with this ack_ref in pending_acks
    with {:ok, channel} <- find_channel_with_ack(state.table, ack_ref),
         {:ok, caller} <- Channel.get_ack_caller(channel, ack_ref) do
      updated_channel = Channel.remove_pending_ack(channel, ack_ref)
      put(state.table, updated_channel)
      {:reply, {:ok, caller}, state}
    else
      :error ->
        {:reply, :error, state}
    end
  end

  @impl true
  def handle_call({:handle_ack_timeout, ack_ref}, _from, state) do
    # Find the channel with this ack_ref in pending_acks
    with {:ok, channel} <- find_channel_with_ack(state.table, ack_ref),
         {:ok, caller} <- Channel.get_ack_caller(channel, ack_ref) do
      updated_channel = Channel.remove_pending_ack(channel, ack_ref)
      put(state.table, updated_channel)
      {:reply, {:ok, caller}, state}
    else
      :error ->
        {:reply, :error, state}
    end
  end

  @impl true
  def terminate(_reason, state) do
    if state.table && :ets.info(state.table) != :undefined do
      :ets.delete(state.table)
    end

    :ok
  end

  # Private helper functions

  # Tuple shape: {ref, channel, topic, join_ref, leave_ref}
  defp put(table, %Channel{} = channel) do
    :ets.insert(table, {channel.ref, channel, channel.topic, channel.join_ref, channel.leave_ref})
  end

  defp find_channel_with_ack(table, ack_ref) do
    channels = :ets.select(table, [{{:_, :"$1", :_, :_, :_}, [], [:"$1"]}])

    if channel =
         Enum.find(channels, fn channel ->
           Map.has_key?(channel.pending_acks, ack_ref)
         end) do
      {:ok, channel}
    else
      :error
    end
  end
end
