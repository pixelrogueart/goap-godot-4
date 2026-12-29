## Editor debugger plugin that receives GOAP runtime data from running agents.
##
## Registers as an [EditorDebuggerPlugin] and captures messages prefixed with
## [code]goap_debug:[/code]. Supports multiple agents via an [OptionButton]
## selector — each agent's state is cached independently so switching is instant.
## Agents are keyed by debug session and node path, so identical scenes running
## in parallel game instances stay separate.
@tool
extends EditorDebuggerPlugin

const MSG_PREFIX := "goap_debug"

var _panel: Control
var _explorer: Control
var _agent_selector: OptionButton
var _agents: Dictionary = {}
var _selected_agent_key := ""

func bind_bottom_panel(bottom_panel) -> void:
	_panel = bottom_panel.debug_panel
	_explorer = bottom_panel.explorer
	_agent_selector = bottom_panel.agent_selector
	_agent_selector.item_selected.connect(_on_agent_selected)

func _has_capture(prefix: String) -> bool:
	return prefix == MSG_PREFIX

func _capture(message: String, data: Array, session_id: int) -> bool:
	if data.size() < 1:
		return false

	var agent_path := str(data[0])
	var agent_key := _make_agent_key(session_id, agent_path)
	var payload := data.slice(1)
	var msg_type = message.replace(MSG_PREFIX + ":", "")

	if msg_type == "registry":
		_register_agent(agent_key, session_id, agent_path, payload)
		return true

	if msg_type == "select":
		if _agents.has(agent_key):
			_select_agent(agent_key)
			_refresh_agent_list()
		return true

	if msg_type == "unselect":
		if agent_key == _selected_agent_key:
			_selected_agent_key = ""
			if _panel and _panel.has_method("clear"):
				_panel.clear()
			if _agent_selector:
				_agent_selector.select(-1)
		return true

	if not _agents.has(agent_key):
		return false

	var agent_data: Dictionary = _agents[agent_key]

	match msg_type:
		"goal":
			agent_data.goal_name = payload[0]
			agent_data.goal_priority = payload[1]
			agent_data.goal_desired_state = payload[2]
		"plan":
			agent_data.plan = payload[0]
		"action":
			agent_data.action_name = payload[0]
		"step":
			agent_data.step_current = payload[0]
			agent_data.step_total = payload[1]
		"world_state":
			agent_data.world_state = payload[0]
		_:
			return false

	if _panel and agent_key == _selected_agent_key:
		_push_to_panel(agent_data, msg_type)

	return true


func _make_agent_key(session_id: int, agent_path: String) -> String:
	return "%d|%s" % [session_id, agent_path]


func _register_agent(agent_key: String, session_id: int, agent_path: String, payload: Array):
	_agents[agent_key] = {
		"session_id": session_id,
		"path": agent_path,
		"goals": payload[0],
		"actions": payload[1],
		"goal_name": "",
		"goal_priority": 0,
		"goal_desired_state": {},
		"plan": [],
		"action_name": "",
		"step_current": 0,
		"step_total": 0,
		"world_state": {},
	}
	_refresh_agent_list()
	if _selected_agent_key == "":
		_select_agent(agent_key)


func _refresh_agent_list():
	if not _agent_selector:
		return
	_agent_selector.clear()
	var labels := _build_agent_labels()
	var idx := 0
	for key in _agents:
		_agent_selector.add_item(labels[key], idx)
		_agent_selector.set_item_metadata(idx, key)
		if key == _selected_agent_key:
			_agent_selector.select(idx)
		idx += 1


## Builds a unique dropdown label per agent: the shortest path suffix that
## distinguishes it from the others, prefixed with the instance number when
## more than one game instance is being debugged at once.
func _build_agent_labels() -> Dictionary:
	var sessions := {}
	for key in _agents:
		sessions[_agents[key].session_id] = true

	var depths := {}
	var labels := {}
	for key in _agents:
		depths[key] = 2
		labels[key] = _path_suffix(_agents[key].path, 2)

	var changed := true
	while changed:
		changed = false
		# Only labels within the same session can clash; the instance prefix
		# already separates sessions.
		var counts := {}
		for key in labels:
			var scoped := [_agents[key].session_id, labels[key]]
			counts[scoped] = counts.get(scoped, 0) + 1
		for key in labels:
			if counts[[_agents[key].session_id, labels[key]]] < 2:
				continue
			var parts := _path_parts(_agents[key].path)
			if depths[key] < parts.size():
				depths[key] += 1
				labels[key] = _path_suffix(_agents[key].path, depths[key])
				changed = true

	if sessions.size() > 1:
		for key in labels:
			labels[key] = "[%d] %s" % [_agents[key].session_id + 1, labels[key]]
	return labels


func _path_parts(agent_path: String) -> PackedStringArray:
	return agent_path.split("/", false)


func _path_suffix(agent_path: String, segments: int) -> String:
	var parts := _path_parts(agent_path)
	if parts.size() <= segments:
		return "/".join(parts)
	return "/".join(parts.slice(parts.size() - segments))


func _select_agent(agent_key: String):
	_selected_agent_key = agent_key
	if not _agents.has(agent_key):
		return
	var agent_data = _agents[agent_key]

	if _panel and _panel.has_method("clear"):
		_panel.clear()

	if _explorer:
		_explorer.set_registry(agent_data.goals, agent_data.actions)

	_push_to_panel(agent_data, "goal")
	_push_to_panel(agent_data, "plan")
	_push_to_panel(agent_data, "action")
	_push_to_panel(agent_data, "step")
	_push_to_panel(agent_data, "world_state")


func _push_to_panel(agent_data: Dictionary, msg_type: String):
	if not _panel:
		return
	match msg_type:
		"goal":
			_panel.on_goal_received(agent_data.goal_name, agent_data.goal_priority, agent_data.goal_desired_state)
		"plan":
			_panel.on_plan_received(agent_data.plan)
		"action":
			_panel.on_action_received(agent_data.action_name)
		"step":
			_panel.on_step_received(agent_data.step_current, agent_data.step_total)
		"world_state":
			_panel.on_world_state_received(agent_data.world_state)


func _on_agent_selected(idx: int):
	var agent_key = _agent_selector.get_item_metadata(idx)
	_select_agent(agent_key)


func _setup_session(session_id: int) -> void:
	# _setup_session fires once per debugger session tab, which the editor
	# reuses across game runs, so clearing must happen on every session start.
	var session := get_session(session_id)
	session.started.connect(_on_session_started.bind(session_id))
	_on_session_started(session_id)


## Drops cached agents for the session that just (re)started. Agents from
## other sessions are kept: with multiple game instances running, each
## instance starts and stops independently.
func _on_session_started(session_id: int) -> void:
	var stale := []
	for key in _agents:
		if _agents[key].session_id == session_id:
			stale.append(key)
	for key in stale:
		_agents.erase(key)
	if _selected_agent_key != "" and not _agents.has(_selected_agent_key):
		_selected_agent_key = ""
		if _panel and _panel.has_method("clear"):
			_panel.clear()
		if not _agents.is_empty():
			_select_agent(_agents.keys()[0])
	_refresh_agent_list()
