--!strict
--[[
	TextSync — operation-based RGA text CRDT for collaborative Luau editing.

	Each Unicode codepoint is a node with a stable (client, sequence) id and a
	left-neighbour id. Deletes are tombstones. Concurrent inserts at the same
	position use a deterministic descending id order, so all peers materialize
	the same source without sending whole-script replacements.

	The CRDT state is serialized into snapshot blobs. That matters: after a
	server compaction, a late joiner must inherit the same character ids and
	tombstones as already-connected editors, not invent ids from current text.

	Text offsets passed to ScriptDocument are UTF-8 byte offsets. Internal
	positions are codepoints; the boundary helpers keep the two representations
	aligned, including for non-ASCII comments and identifiers.
]]

export type DeleteRun = { c: number, n: number, l: number }
export type Operation = {
	t: string,
	id: string,
	a: string,
	c: number,
	n: number,
	s: string,
	d: { DeleteRun },
}

type Node = {
	author: number,
	seq: number,
	parent: string,
	char: string,
	deleted: boolean,
}

export type State = {
	scriptId: string,
	nodes: { [string]: Node },
	children: { [string]: { string } },
	nodeCount: number,
	_visible: { string }?,
	_text: string?,
	_revision: number?,
	_seed: boolean?,
	_packed: buffer?,
}

local TextSync = {}
local ROOT = "0:0"
local MAGIC = "UCTX"
local FORMAT_VERSION = 1
local HEADER_BYTES = 9
local RECORD_FIXED_BYTES = 18
local MAX_INSERT_CODEPOINTS = 1_000_000
local MAX_SNAPSHOT_NODES = 8_000_000

local function keyOf(author: number, seq: number): string
	return tostring(author) .. ":" .. tostring(seq)
end

local function insertChild(state: State, parent: string, id: string)
	local list = state.children[parent]
	if list == nil then
		list = {}
		state.children[parent] = list
	end
	local node = state.nodes[id]
	local index = #list + 1
	while index > 1 do
		local previous = state.nodes[list[index - 1]]
		if previous.author < node.author or (previous.author == node.author and previous.seq < node.seq) then
			index -= 1
		else
			break
		end
	end
	table.insert(list, index, id)
end

local function invalidate(state: State)
	state._revision = (state._revision or 0) + 1
	state._visible = nil
	state._text = nil
end

local function addNode(state: State, author: number, seq: number, parent: string, char: string, deleted: boolean)
	local id = keyOf(author, seq)
	local previous = state.nodes[id]
	if previous then
		if previous.char ~= char or previous.parent ~= parent then
			error("text CRDT id collision at " .. id)
		end
		if deleted then
			previous.deleted = true
		end
		return id
	end
	if parent ~= ROOT and state.nodes[parent] == nil then
		error("text CRDT insertion anchor is missing: " .. parent)
	end
	state.nodes[id] = {
		author = author,
		seq = seq,
		parent = parent,
		char = char,
		deleted = deleted,
	}
	state.nodeCount += 1
	insertChild(state, parent, id)
	return id
end

local function materialize(state: State): ({ string }, string)
	if state._visible and state._text then
		return state._visible, state._text
	end
	local visible: { string } = {}
	local text: { string } = {}
	local stack: { string } = {}
	local roots = state.children[ROOT] or {}
	for i = #roots, 1, -1 do
		table.insert(stack, roots[i])
	end
	while #stack > 0 do
		local id = table.remove(stack) :: string
		local node = state.nodes[id]
		if node and not node.deleted then
			table.insert(visible, id)
			table.insert(text, node.char)
		end
		local children = state.children[id]
		if children then
			for i = #children, 1, -1 do
				table.insert(stack, children[i])
			end
		end
	end
	local joined = table.concat(text)
	state._visible = visible
	state._text = joined
	return visible, joined
end

function TextSync.New(scriptId: string, text: string, checkpoint: (() -> ())?): State
	local codepointCount = utf8.len(text)
	if codepointCount == nil or codepointCount > MAX_SNAPSHOT_NODES then
		error("script text is invalid UTF-8 or exceeds the CRDT node limit")
	end
	local state: State = {
		scriptId = scriptId,
		nodes = {},
		children = {},
		nodeCount = 0,
		_visible = {},
		_text = "",
	}
	local parent = ROOT
	local seq = 0
	local visible: { string } = {}
	for _, codepoint in utf8.codes(text) do
		seq += 1
		if checkpoint and seq % 2048 == 0 then checkpoint() end
		local char = utf8.char(codepoint)
		local id = addNode(state, 0, seq, parent, char, false)
		table.insert(visible, id)
		parent = id
	end
	state._visible = visible
	state._text = text
	return state
end

-- Cold scripts need their text, not two hash tables for every character.
-- Untouched sources are deterministic. Edited sources retain all UCTX anchors.
function TextSync.Seed(scriptId: string, text: string): State
	local count = utf8.len(text)
	if count == nil or count > MAX_SNAPSHOT_NODES then
		error("script text is invalid UTF-8 or exceeds the CRDT node limit")
	end
	return { scriptId = scriptId, nodes = {}, children = {}, nodeCount = count, _seed = true, _text = text }
end

local function expand(state: State, checkpoint: (() -> ())?)
	if not state._seed and not state._packed then return end
	local full = if state._seed then TextSync.New(state.scriptId, state._text :: string, checkpoint)
		else TextSync.Deserialize(state.scriptId, state._packed :: buffer, checkpoint)
	state.nodes, state.children, state._visible = full.nodes, full.children, full._visible
	state._seed, state._packed = nil, nil
end

function TextSync.GetText(state: State): string
	if state._text ~= nil then return state._text end
	local _, text = materialize(state)
	return text
end

function TextSync.NodeCount(state: State): number
	return state.nodeCount
end

local function validUInt(value: any, minimum: number): boolean
	return type(value) == "number" and value >= minimum and value <= 4_294_967_295 and value % 1 == 0
end

local function finiteNumber(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function validDeleteRun(run: any): boolean
	return type(run) == "table"
		and validUInt(run.c, 0)
		and validUInt(run.n, 1)
		and validUInt(run.l, 1)
		and run.l <= MAX_SNAPSHOT_NODES
		and run.n + run.l - 1 <= 4_294_967_295
end

local function markDeleteRun(state: State, run: DeleteRun)
	for seq = run.n, run.n + run.l - 1 do
		local node = state.nodes[keyOf(run.c, seq)]
		if node then
			node.deleted = true
		end
	end
end

function TextSync.Apply(state: State, op: Operation, checkpoint: (() -> ())?): (boolean, string?)
	expand(state, checkpoint)
	if type(op) ~= "table" then
		return false, "text operation is not an object"
	end
	if op.t ~= "text" or op.id ~= state.scriptId then
		return false, "text operation does not match its script"
	end
	if op.d ~= nil and type(op.d) ~= "table" then
		return false, "invalid text delete list"
	end
	if op.a ~= nil and type(op.a) ~= "string" then
		return false, "invalid text insertion anchor"
	end
	if not validUInt(op.c, 1) then
		return false, "invalid text operation author"
	end
	if not validUInt(op.n, 1) then
		return false, "invalid text operation sequence"
	end
	if op.s ~= nil and type(op.s) ~= "string" then
		return false, "invalid text insertion"
	end

	-- Validate every deletion reference and the complete insertion chain before
	-- mutating anything. A malformed remote op must never leave partial edits.
	local deleteCount = 0
	for _, run in op.d or {} do
		if not validDeleteRun(run) then
			return false, "invalid text delete range"
		end
		deleteCount += run.l
		if deleteCount > state.nodeCount then
			return false, "text delete ranges exceed the known node count"
		end
		for seq = run.n, run.n + run.l - 1 do
			if state.nodes[keyOf(run.c, seq)] == nil then
				return false, "text delete range references a missing node"
			end
		end
	end

	local insertion = if type(op.s) == "string" then op.s else ""
	local insertCount = if #insertion > 0 then utf8.len(insertion) else 0
	local author = op.c
	local startSeq = op.n
	local firstParent = if op.a ~= nil and op.a ~= "" then op.a else ROOT
	local planned: { [string]: { char: string, parent: string } } = {}
	local plannedCount = 0
	if #insertion > 0 then
		if insertCount == nil or insertCount > MAX_INSERT_CODEPOINTS or startSeq + insertCount > 4_294_967_295 then
			return false, "invalid or oversized text insertion"
		end
		if firstParent ~= ROOT and state.nodes[firstParent] == nil then
			return false, "text insertion anchor is not present"
		end
		local parent = firstParent
		local sequence = startSeq
		for _, codepoint in utf8.codes(insertion) do
			local char = utf8.char(codepoint)
			local id = keyOf(author, sequence)
			local existing = state.nodes[id]
			if existing then
				if existing.char ~= char or existing.parent ~= parent then
					return false, "text CRDT id collision at " .. id
				end
			else
				local plannedParent = planned[parent]
				if parent ~= ROOT and state.nodes[parent] == nil and plannedParent == nil then
					return false, "text insertion chain has a missing anchor"
				end
				planned[id] = { char = char, parent = parent }
				plannedCount += 1
			end
			parent = id
			sequence += 1
		end
	end
	if state.nodeCount + plannedCount > MAX_SNAPSHOT_NODES then
		return false, "text state exceeds the snapshot node limit"
	end

	for _, run in op.d or {} do
		markDeleteRun(state, run)
	end
	if #insertion > 0 then
		local parent = firstParent
		local sequence = startSeq
		for _, codepoint in utf8.codes(insertion) do
			parent = addNode(state, author, sequence, parent, utf8.char(codepoint), false)
			sequence += 1
		end
	end
	invalidate(state)
	return true, nil
end

local function byteOffsetToIndex(visible: { string }, state: State, offset: number, roundUp: boolean): number
	local wanted = math.max(0, offset)
	local bytes = 0
	for i, id in visible do
		local size = #state.nodes[id].char
		local after = bytes + size
		if wanted < after then
			return if roundUp then i else i - 1
		elseif wanted == after then
			return i
		end
		bytes = after
	end
	return #visible
end

local function deleteRuns(state: State, visible: { string }, first: number, last: number): { DeleteRun }
	local out: { DeleteRun } = {}
	local previousAuthor, previousSeq = -1, -1
	local current: DeleteRun? = nil
	for index = first, last do
		local node = state.nodes[visible[index]]
		if current and node.author == previousAuthor and node.seq == previousSeq + 1 then
			current.l += 1
		else
			current = { c = node.author, n = node.seq, l = 1 }
			table.insert(out, current)
		end
		previousAuthor, previousSeq = node.author, node.seq
	end
	return out
end

function TextSync.ReplaceRange(
	state: State,
	startByte: number,
	endByte: number,
	replacement: string,
	author: number,
	nextSequence: number
): (Operation?, number, string?)
	expand(state)
	local visible, currentText = materialize(state)
	if type(replacement) ~= "string" or utf8.len(replacement) == nil then
		return nil, nextSequence, "replacement is not valid UTF-8"
	end
	local startIndex = byteOffsetToIndex(visible, state, math.clamp(startByte, 0, #currentText), false)
	local endIndex = byteOffsetToIndex(visible, state, math.clamp(endByte, 0, #currentText), true)
	if endIndex < startIndex then
		endIndex = startIndex
	end
	local insertCount = utf8.len(replacement) or 0
	if insertCount > MAX_INSERT_CODEPOINTS or nextSequence + insertCount > 4_294_967_295 then
		return nil, nextSequence, "text edit is too large"
	end
	if startIndex == endIndex and replacement == "" then
		return nil, nextSequence, nil
	end
	local deletes = if endIndex > startIndex then deleteRuns(state, visible, startIndex + 1, endIndex) else {}
	local anchor = if startIndex > 0 then visible[startIndex] else ROOT
	local op: Operation = {
		t = "text",
		id = state.scriptId,
		a = anchor,
		c = author,
		n = nextSequence,
		s = replacement,
		d = deletes,
	}
	local ok, err = TextSync.Apply(state, op)
	if not ok then
		return nil, nextSequence, err
	end
	return op, nextSequence + insertCount, nil
end

local function isUtf8Continuation(byte: number?): boolean
	return byte ~= nil and byte >= 0x80 and byte <= 0xBF
end

-- Returns one UTF-8-safe contiguous replacement from oldText to newText.
function TextSync.Diff(oldText: string, newText: string): (number, number, string)
	if oldText == newText then
		return 0, 0, ""
	end
	local prefix = 0
	local limit = math.min(#oldText, #newText)
	while prefix < limit and string.byte(oldText, prefix + 1) == string.byte(newText, prefix + 1) do
		prefix += 1
	end
	while prefix > 0 and (isUtf8Continuation(string.byte(oldText, prefix + 1)) or isUtf8Continuation(string.byte(newText, prefix + 1))) do
		prefix -= 1
	end
	local suffix = 0
	while suffix < #oldText - prefix and suffix < #newText - prefix do
		if string.byte(oldText, #oldText - suffix) ~= string.byte(newText, #newText - suffix) then
			break
		end
		suffix += 1
	end
	local oldEnd = #oldText - suffix
	local newEnd = #newText - suffix
	while oldEnd < #oldText and isUtf8Continuation(string.byte(oldText, oldEnd + 1)) do
		oldEnd += 1
	end
	while newEnd < #newText and isUtf8Continuation(string.byte(newText, newEnd + 1)) do
		newEnd += 1
	end
	oldEnd = math.max(prefix, oldEnd)
	newEnd = math.max(prefix, newEnd)
	return prefix, oldEnd, string.sub(newText, prefix + 1, newEnd)
end

local LINE_INDEX_STRIDE = 128
local LINE_INDEX_MIN_BYTES = 4096
local LINE_INDEX_LINEAR_FRACTION = 2 / 3
local LINE_INDEX_FORCE_RANGE_COUNT = 64
type LineIndex = { starts: { number }, lineCount: number }

local function directLineCharToOffset(text: string, line: number, character: number): number
	if not finiteNumber(line) or not finiteNumber(character) then
		return #text
	end
	local wantedLine = math.clamp(math.floor(line), 1, #text + 1)
	local wantedChar = math.clamp(math.floor(character), 1, #text + 1)
	local lineStart = 1
	for _ = 2, wantedLine do
		local newline = string.find(text, "\n", lineStart, true)
		if newline == nil then
			return #text
		end
		lineStart = newline + 1
	end
	local newline = string.find(text, "\n", lineStart, true)
	local lineEnd = newline or (#text + 1)
	return math.clamp(lineStart + wantedChar - 2, lineStart - 1, lineEnd - 1)
end

-- Sparse line starts keep coordinate conversion fast without allocating one
-- table entry per line in minified or generated multi-megabyte scripts.
local function buildLineIndex(text: string): LineIndex
	local starts: { number } = { 1 }
	local lineCount = 1
	for i = 1, #text do
		if string.byte(text, i) == 10 then
			lineCount += 1
			if (lineCount - 1) % LINE_INDEX_STRIDE == 0 then
				table.insert(starts, i + 1)
			end
		end
	end
	return { starts = starts, lineCount = lineCount }
end

-- Converts ScriptDocument's 1-based UTF-8 byte line/character to a 0-based
-- absolute byte offset. The sparse index bounds each lookup to at most 127
-- newline searches, regardless of total source length.
local function lineCharToOffset(index: LineIndex, text: string, line: number, character: number): number
	if not finiteNumber(line) or not finiteNumber(character) then
		return #text
	end
	local wantedLine = math.max(1, math.floor(line))
	if wantedLine > index.lineCount then
		return #text
	end
	local wantedChar = math.clamp(math.floor(character), 1, #text + 1)
	local block = math.floor((wantedLine - 1) / LINE_INDEX_STRIDE) + 1
	local currentLine = (block - 1) * LINE_INDEX_STRIDE + 1
	local lineStart = index.starts[block]
	while currentLine < wantedLine do
		local newline = string.find(text, "\n", lineStart, true)
		if newline == nil then
			return #text
		end
		lineStart = newline + 1
		currentLine += 1
	end
	local newline = string.find(text, "\n", lineStart, true)
	local lineEnd = newline or (#text + 1)
	return math.clamp(lineStart + wantedChar - 2, lineStart - 1, lineEnd - 1)
end

local function offsetToLineChar(index: LineIndex, text: string, offset: number): (number, number)
	local safeOffset = if finiteNumber(offset) then math.floor(offset) else 0
	local target = math.clamp(safeOffset, 0, #text)
	local low, high = 1, #index.starts
	local block = 1
	while low <= high do
		local middle = math.floor((low + high) / 2)
		if index.starts[middle] <= target + 1 then
			block = middle
			low = middle + 1
		else
			high = middle - 1
		end
	end
	local line = (block - 1) * LINE_INDEX_STRIDE + 1
	local lineStart = index.starts[block]
	while true do
		local newline = string.find(text, "\n", lineStart, true)
		if newline == nil or newline > target then
			break
		end
		line += 1
		lineStart = newline + 1
	end
	return line, target - lineStart + 2
end

-- Public helpers retain the same 1-based ScriptDocument coordinates.
function TextSync.LineCharToOffset(text: string, line: number, character: number): number
	if not finiteNumber(line) or not finiteNumber(character) then
		return #text
	end
	if math.floor(line) <= LINE_INDEX_STRIDE then
		return directLineCharToOffset(text, line, character)
	end
	return lineCharToOffset(buildLineIndex(text), text, line, character)
end

function TextSync.OffsetToLineChar(text: string, offset: number): (number, number)
	local line, character = TextSync.OffsetsToLineChars(text, offset, offset)
	return line, character
end

function TextSync.OffsetsToLineChars(text: string, startOffset: number, endOffset: number): (number, number, number, number)
	local safeStart = if finiteNumber(startOffset) then math.floor(startOffset) else 0
	local safeEnd = if finiteNumber(endOffset) then math.floor(endOffset) else 0
	local startTarget = math.clamp(safeStart, 0, #text)
	local endTarget = math.clamp(safeEnd, 0, #text)
	local limit = math.max(startTarget, endTarget)
	if #text < LINE_INDEX_MIN_BYTES or limit <= #text * LINE_INDEX_LINEAR_FRACTION then
		local line, lineStart = 1, 1
		local startLine, startCharacter = 1, 1
		local endLine, endCharacter = 1, 1
		for i = 1, limit do
			if string.byte(text, i) == 10 then
				line += 1
				lineStart = i + 1
			end
			if i == startTarget then
				startLine, startCharacter = line, startTarget - lineStart + 2
			end
			if i == endTarget then
				endLine, endCharacter = line, endTarget - lineStart + 2
			end
		end
		return startLine, startCharacter, endLine, endCharacter
	end
	local index = buildLineIndex(text)
	local startLine, startCharacter = offsetToLineChar(index, text, startOffset)
	local endLine, endCharacter = offsetToLineChar(index, text, endOffset)
	return startLine, startCharacter, endLine, endCharacter
end

function TextSync.ApplyDocumentChanges(
	state: State,
	oldText: string,
	newText: string,
	changes: any,
	author: number,
	nextSequence: number
): ({ Operation }, number, string?)
	expand(state)
	local ops: { Operation } = {}
	if type(oldText) ~= "string" or utf8.len(oldText) == nil then
		return ops, nextSequence, "previous document text is not valid UTF-8"
	end
	if type(newText) ~= "string" or utf8.len(newText) == nil then
		return ops, nextSequence, "new document text is not valid UTF-8"
	end

	local parsed: { { start: number, finish: number, text: string } } = {}
	local changesValid = type(changes) == "table"
	local forceLineIndex = changesValid and #changes >= LINE_INDEX_FORCE_RANGE_COUNT
	local lineIndex: LineIndex? = nil
	local function coordinateToOffset(line: number, character: number): number
		if lineIndex == nil and not forceLineIndex and finiteNumber(line) and math.floor(line) <= LINE_INDEX_STRIDE then
			return directLineCharToOffset(oldText, line, character)
		end
		if lineIndex == nil then
			lineIndex = buildLineIndex(oldText)
		end
		return lineCharToOffset(lineIndex :: LineIndex, oldText, line, character)
	end
	if changesValid then
		for _, change in changes do
			if type(change) ~= "table" then
				changesValid = false
				break
			end
			local range = change.range
			local start = type(range) == "table" and range.start
			local finish = type(range) == "table" and range["end"]
			if type(start) ~= "table" or type(finish) ~= "table"
				or not finiteNumber(start.line) or not finiteNumber(start.character)
				or not finiteNumber(finish.line) or not finiteNumber(finish.character)
				or type(change.text) ~= "string" or utf8.len(change.text) == nil then
				changesValid = false
				break
			end
			table.insert(parsed, {
				start = coordinateToOffset(start.line, start.character),
				finish = coordinateToOffset(finish.line, finish.character),
				text = change.text,
			})
		end
	end
	table.sort(parsed, function(a, b)
		return a.start > b.start
	end)
	local lastStart = math.huge
	local valid = changesValid and #parsed > 0
	local inserted = 0
	local sequence = nextSequence
	local hasOperation = false
	for _, change in parsed do
		if change.finish < change.start or change.finish > lastStart then
			valid = false
			break
		end
		lastStart = change.start
		local insertCount = utf8.len(change.text)
		if insertCount == nil then
			valid = false
			break
		end
		if change.finish > change.start or insertCount > 0 then
			hasOperation = true
		end
		inserted += insertCount
		if insertCount > 0 then
			if insertCount > MAX_INSERT_CODEPOINTS or not validUInt(author, 1) or not validUInt(sequence, 1)
				or sequence + insertCount > 4_294_967_295 then
				valid = false
				break
			end
			for _ in utf8.codes(change.text) do
				if state.nodes[keyOf(author, sequence)] then
					valid = false
					break
				end
				sequence += 1
			end
			if not valid then
				break
			end
		end
	end
	if hasOperation and (not validUInt(author, 1) or not validUInt(nextSequence, 1)) then
		valid = false
	end
	if state.nodeCount + inserted > MAX_SNAPSHOT_NODES then
		valid = false
	end
	if valid then
		for _, change in parsed do
			local op, nextSeq, err = TextSync.ReplaceRange(state, change.start, change.finish, change.text, author, nextSequence)
			nextSequence = nextSeq
			if err then
				return ops, nextSequence, err
			end
			if op then
				table.insert(ops, op)
			end
		end
	end
	if not valid or TextSync.GetText(state) ~= newText then
		local current = TextSync.GetText(state)
		local start, finish, replacement = TextSync.Diff(current, newText)
		local op, nextSeq, err = TextSync.ReplaceRange(state, start, finish, replacement, author, nextSequence)
		nextSequence = nextSeq
		if err then
			return ops, nextSequence, err
		end
		if op then
			table.insert(ops, op)
		end
	end
	return ops, nextSequence, nil
end

-- UCTX v1 identifies parents by ID, not position. Ordered child lists
-- give a stable traversal without sorting every character of the script.
function TextSync.Serialize(state: State, checkpoint: (() -> ())?): buffer
	if state._packed then return state._packed end
	if state._seed then
		local source = state._text :: string
		local revision = state._revision
		local out = buffer.create(HEADER_BYTES + RECORD_FIXED_BYTES * state.nodeCount + #source)
		buffer.writestring(out, 0, MAGIC)
		buffer.writeu8(out, 4, FORMAT_VERSION)
		buffer.writeu32(out, 5, state.nodeCount)
		local pos, seq = HEADER_BYTES, 0
		for _, cp in utf8.codes(source) do
			local char = utf8.char(cp)
			buffer.writeu32(out, pos + 12, seq)
			seq += 1
			buffer.writeu32(out, pos + 4, seq)
			buffer.writeu8(out, pos + 17, #char)
			buffer.writestring(out, pos + RECORD_FIXED_BYTES, char)
			pos += RECORD_FIXED_BYTES + #char
			if checkpoint and seq % 2048 == 0 then
				checkpoint()
				if revision ~= state._revision then error("Script changed during snapshot", 0) end
			end
		end
		return out
	end
	local revision = state._revision
	local function pause()
		if checkpoint then checkpoint() end
		if revision ~= state._revision then error("Script changed during snapshot", 0) end
	end
	local count = state.nodeCount
	if count > MAX_SNAPSHOT_NODES then error("text snapshot is too large") end
	local byteCount = HEADER_BYTES + RECORD_FIXED_BYTES * count
	local seen = 0
	for _, node in state.nodes do
		byteCount += #node.char
		seen += 1
		if seen % 2048 == 0 then pause() end
	end
	if seen ~= count then error("text CRDT node count is inconsistent") end
	local out = buffer.create(byteCount)
	buffer.writestring(out, 0, MAGIC)
	buffer.writeu8(out, 4, FORMAT_VERSION)
	buffer.writeu32(out, 5, count)
	local offset = HEADER_BYTES
	local stack: { string } = {}
	local roots = state.children[ROOT] or {}
	for i = #roots, 1, -1 do table.insert(stack, roots[i]) end
	local written = 0
	while #stack > 0 do
		local id = table.remove(stack) :: string
		local node = state.nodes[id]
		local parent = state.nodes[node.parent]
		if not parent and node.parent ~= ROOT then error("missing text parent") end
		buffer.writeu32(out, offset, node.author)
		buffer.writeu32(out, offset + 4, node.seq)
		buffer.writeu32(out, offset + 8, if parent then parent.author else 0)
		buffer.writeu32(out, offset + 12, if parent then parent.seq else 0)
		buffer.writeu8(out, offset + 16, if node.deleted then 1 else 0)
		buffer.writeu8(out, offset + 17, #node.char)
		buffer.writestring(out, offset + RECORD_FIXED_BYTES, node.char)
		offset += RECORD_FIXED_BYTES + #node.char
		-- Descendants of tombstones are still valid insertion anchors.
		local children = state.children[id]
		if children then
			for i = #children, 1, -1 do table.insert(stack, children[i]) end
		end
		written += 1
		if written % 2048 == 0 then pause() end
	end
	if written ~= count or offset ~= byteCount then error("incomplete text snapshot") end
	return out
end

function TextSync.Deserialize(scriptId: string, input: buffer, checkpoint: (() -> ())?): State
	if type(scriptId) ~= "string" then
		error("text snapshot has no script id")
	end
	if buffer.len(input) < HEADER_BYTES or buffer.readstring(input, 0, 4) ~= MAGIC then
		error("bad text snapshot header")
	end
	if buffer.readu8(input, 4) ~= FORMAT_VERSION then
		error("unsupported text snapshot version")
	end
	local count = buffer.readu32(input, 5)
	if count > MAX_SNAPSHOT_NODES then
		error("text snapshot is too large")
	end
	local state: State = { scriptId = scriptId, nodes = {}, children = {}, nodeCount = 0 }
	local offset = HEADER_BYTES
	for i = 1, count do
		if checkpoint and i % 2048 == 0 then checkpoint() end
		if offset + RECORD_FIXED_BYTES > buffer.len(input) then
			error("truncated text snapshot")
		end
		local author = buffer.readu32(input, offset)
		local seq = buffer.readu32(input, offset + 4)
		local parentAuthor = buffer.readu32(input, offset + 8)
		local parentSeq = buffer.readu32(input, offset + 12)
		local flags = buffer.readu8(input, offset + 16)
		local charBytes = buffer.readu8(input, offset + 17)
		if seq == 0 or flags > 1 then
			error("text snapshot contains an invalid node id or flags")
		end
		if charBytes < 1 or charBytes > 4 or offset + RECORD_FIXED_BYTES + charBytes > buffer.len(input) then
			error("bad text snapshot character record")
		end
		local char = buffer.readstring(input, offset + RECORD_FIXED_BYTES, charBytes)
		if utf8.len(char) ~= 1 then
			error("text snapshot contains an invalid codepoint")
		end
		local parent = if parentAuthor == 0 and parentSeq == 0 then ROOT else keyOf(parentAuthor, parentSeq)
		local id = keyOf(author, seq)
		if state.nodes[id] then
			error("duplicate text snapshot node " .. id)
		end
		state.nodes[id] = { author = author, seq = seq, parent = parent, char = char, deleted = flags == 1 }
		offset += RECORD_FIXED_BYTES + charBytes
	end
	if offset ~= buffer.len(input) then
		error("text snapshot has trailing bytes")
	end
	state.nodeCount = count

	-- Build child lists in linear time, then sort each sibling set once.
	-- Repeated sorted insertion here becomes quadratic for long-lived scripts
	-- with many edits at the same anchor.
	local processed = 0
	for id, node in state.nodes do
		processed += 1
		if checkpoint and processed % 2048 == 0 then checkpoint() end
		if node.parent ~= ROOT and state.nodes[node.parent] == nil then
			error("text snapshot refers to a missing parent")
		end
		local children = state.children[node.parent]
		if children == nil then
			children = {}
			state.children[node.parent] = children
		end
		table.insert(children, id)
	end
	for _, siblings in state.children do
		processed += 1
		if checkpoint and processed % 2048 == 0 then checkpoint() end
		if #siblings < 2 then continue end
		table.sort(siblings, function(a, b)
			local left, right = state.nodes[a], state.nodes[b]
			return left.author == right.author and left.seq > right.seq or left.author > right.author
		end)
	end

	-- Every node must be reachable from ROOT. Missing parents are caught
	-- above; any remaining nodes are part of a cycle or another bad component.
	-- Each ID has exactly one parent, so a cycle cannot be reached
	-- from ROOT. Count reachable nodes while materializing once.
	local visible: { string } = {}
	local text: { string } = {}
	local stack: { string } = {}
	local roots = state.children[ROOT] or {}
	for i = #roots, 1, -1 do
		table.insert(stack, roots[i])
	end
	local reachable = 0
	while #stack > 0 do
		local id = table.remove(stack) :: string
		local node = state.nodes[id]
		if not node.deleted then
			table.insert(visible, id)
			table.insert(text, node.char)
		end
		reachable += 1
		if checkpoint and reachable % 2048 == 0 then checkpoint() end
		local children = state.children[id]
		if children then
			for i = #children, 1, -1 do
				table.insert(stack, children[i])
			end
		end
	end
	if reachable ~= count then
		error("text snapshot contains unreachable nodes or a cycle")
	end
	state._visible = visible
	state._text = table.concat(text)
	return state
end

-- Keep a join's history in wire form. Handles are byte offsets, with zero
-- reserved for ROOT. No per-character node, child table or string ID is needed.
-- Input is never mutated. Publish the result only once every operation passes.
local function replayPacked(id: string, input: buffer, ops: { Operation }, checkpoint: (() -> ())?): State
	local size = buffer.len(input)
	assert(type(id) == "string" and size >= HEADER_BYTES and buffer.readstring(input,0,4) == MAGIC, "bad text snapshot header")
	assert(buffer.readu8(input,4) == FORMAT_VERSION, "unsupported text snapshot version")
	local count = buffer.readu32(input,5)
	assert(count <= MAX_SNAPSHOT_NODES and count * 19 <= size - HEADER_BYTES, "invalid text snapshot size")
	local bytes = size
	for _,op in ops do
		assert(op.t == "text" and op.id == id and validUInt(op.c,1) and validUInt(op.n,1), "invalid text operation")
		assert((op.d == nil or type(op.d) == "table") and (op.a == nil or type(op.a) == "string"), "invalid deletion or anchor")
		assert(op.s == nil or type(op.s) == "string", "invalid text insertion")
		if op.s and #op.s > 0 then
			local n = utf8.len(op.s)
			assert(n and n <= MAX_INSERT_CODEPOINTS and op.n+n <= 4294967295, "invalid text insertion length")
			bytes += n * RECORD_FIXED_BYTES + #op.s
		end
	end
	-- Extremely repetitive retries must not force a large scratch allocation.
	if bytes > size + MAX_SNAPSHOT_NODES * 22 then
		local hot = TextSync.Deserialize(id,input,checkpoint)
		for _,op in ops do assert(TextSync.Apply(hot,op,checkpoint)) end
		TextSync.Compact(hot,checkpoint)
		return hot
	end
	local raw = input
	if #ops > 0 then
		raw = buffer.create(bytes)
		buffer.copy(raw,0,input)
	end
	local byAuthor: { [number]: { [number]: number } } = {}
	local first: { [number]: number } = {}
	local sibling: { [number]: number } = {}
	local read = buffer.readu32
	local function find(a: number, s: number): number?
		if a == 0 and s == 0 then return 0 end
		local row = byAuthor[a]
		return row and row[s]
	end
	local function link(p: number, a: number, s: number, parent: number)
		local row = byAuthor[a]
		if not row then row = {}; byAuthor[a] = row end
		assert(not row[s],"duplicate text snapshot node")
		row[s] = p
		local child = first[parent]
		local prev = 0
		while child do
			local ca = read(raw,child)
			if ca < a or (ca == a and read(raw,child+4) < s) then break end
			prev,child = child,sibling[child]
		end
		if child then sibling[p] = child end
		if prev == 0 then first[parent] = p else sibling[prev] = p end
	end
	local pos = HEADER_BYTES
	for i=1,count do
		if checkpoint and i%4096==0 then checkpoint() end
		assert(pos+RECORD_FIXED_BYTES <= size,"truncated text snapshot")
		local n = buffer.readu8(raw,pos+17)
		local seq = read(raw,pos+4)
		assert(seq>0 and buffer.readu8(raw,pos+16)<=1 and n>=1 and n<=4 and pos+18+n<=size,"invalid text record")
		assert(utf8.len(buffer.readstring(raw,pos+18,n))==1,"invalid codepoint")
		local parent = find(read(raw,pos+8),read(raw,pos+12))
		if not parent then
			-- Older snapshots could list children before parents. Let the
			-- general reader resolve them and check for cycles/missing parents.
			local hot = TextSync.Deserialize(id,input,checkpoint)
			for _,op in ops do assert(TextSync.Apply(hot,op,checkpoint)) end
			TextSync.Compact(hot,checkpoint)
			return hot
		end
		link(pos,read(raw,pos),seq,parent)
		pos += 18+n
	end
	assert(pos==size,"trailing text snapshot bytes")
	for _,op in ops do
		local deleted=0
		for _,run in op.d or {} do
			assert(validDeleteRun(run),"invalid delete range")
			deleted+=run.l
			assert(deleted<=count,"oversized delete")
			for s=run.n,run.n+run.l-1 do
				if checkpoint and s%4096==0 then checkpoint() end
				local target=assert(find(run.c,s),"missing delete target")
				buffer.writeu8(raw,target+16,1)
			end
		end
		if not op.s or #op.s==0 then continue end
		local anchor=if not op.a or op.a=="" then ROOT else op.a
		local aa,ss=string.match(anchor,"^(%d+):(%d+)$")
		local a,s=assert(tonumber(aa)),assert(tonumber(ss))
		assert(keyOf(a,s)==anchor,"invalid anchor")
		local parent=assert(find(a,s),"missing anchor")
		local seq=op.n
		for _,cp in utf8.codes(op.s) do
			if checkpoint and seq%4096==0 then checkpoint() end
			local char=utf8.char(cp)
			local old=find(op.c,seq)
			if old then
				assert(read(raw,old+8)==a and read(raw,old+12)==s
					and buffer.readstring(raw,old+18,buffer.readu8(raw,old+17))==char,"text ID collision")
				parent=old
			else
				count+=1
				assert(count<=MAX_SNAPSHOT_NODES,"too many text nodes")
				buffer.writeu32(raw,pos,op.c)
				buffer.writeu32(raw,pos+4,seq)
				buffer.writeu32(raw,pos+8,a)
				buffer.writeu32(raw,pos+12,s)
				buffer.writeu8(raw,pos+17,#char)
				buffer.writestring(raw,pos+18,char)
				link(pos,op.c,seq,parent)
				parent=pos
				pos+=18+#char
			end
			a,s=op.c,seq
			seq+=1
		end
	end
	local output=if #ops==0 then input else buffer.create(pos)
	if output~=input then
		buffer.copy(output,0,input,0,HEADER_BYTES)
		buffer.writeu32(output,5,count)
	end
	local text=buffer.create(pos-HEADER_BYTES-count*18)
	local stack: { number } = {}
	local offset,visible=HEADER_BYTES,0
	local node=first[0]
	local visited=0
	while node do
		visited+=1
		if checkpoint and visited%4096==0 then checkpoint() end
		local n=buffer.readu8(raw,node+17)
		if output~=input then buffer.copy(output,offset,raw,node,18+n) end
		if buffer.readu8(raw,node+16)==0 then
			buffer.copy(text,visible,raw,node+18,n)
			visible+=n
		end
		offset+=18+n
		if sibling[node] then table.insert(stack,sibling[node]) end
		node=first[node] or table.remove(stack)
	end
	assert(visited==count and offset==pos,"incomplete text traversal")
	return {scriptId=id,nodes={},children={},nodeCount=count,_text=buffer.readstring(text,0,visible),_packed=output}
end

function TextSync.LoadCold(scriptId: string, input: buffer, checkpoint: (() -> ())?): State
	return replayPacked(scriptId,input,{},checkpoint)
end

function TextSync.Replay(state: State, ops: { Operation }, checkpoint: (() -> ())?)
	if #ops==0 then return end
	local result=replayPacked(state.scriptId,TextSync.Serialize(state,checkpoint),ops,checkpoint)
	state.nodes,state.children,state.nodeCount=result.nodes,result.children,result.nodeCount
	state._seed,state._visible=nil,nil
	state._text,state._packed=result._text,result._packed
	state._revision=(state._revision or 0)+#ops
end

function TextSync.Compact(state: State, checkpoint: (() -> ())?)
	if state._seed or state._packed then return end
	local text = TextSync.GetText(state)
	local bytes = TextSync.Serialize(state, checkpoint)
	state._text, state._packed = text, bytes
	state.nodes, state.children, state._visible = {}, {}, nil
end

return TextSync
