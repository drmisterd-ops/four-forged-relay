extends SceneTree
# One short-lived room code, one host, up to three guests. No match state or disk storage.
var listener=TCPServer.new()
var peers={}
var rooms={}
var rng=Crypto.new()
var failures=[]
var retired={}
func allocate_code():
	var now=Time.get_ticks_msec()
	for k in retired.keys():
		if retired[k]<=now: retired.erase(k)
	var n=rng.generate_random_bytes(4).decode_u32(0)%9000
	for i in range(9000):
		var candidate=str(1000+(n+i)%9000)
		if not rooms.has(candidate) and not retired.has(candidate): return candidate
	return ""

func _initialize():
	var hosted=OS.get_environment("PORT")
	var port=int(hosted) if hosted.is_valid_int() else 8791
	if listener.listen(port,"127.0.0.1" if hosted=="" else "0.0.0.0")!=OK:
		quit(1); return
	print("Four Forged relay listening on ",port)
	process_frame.connect(poll)
func close_peer(s):
	if not peers.has(s): return
	var p=peers[s]
	peers.erase(s)
	s.close()
	if not rooms.has(p.key): return
	var room=rooms[p.key]
	room.erase(p.id)
	if p.id==0:
		rooms.erase(p.key)
		if p.key.length()==4: retired[p.key]=Time.get_ticks_msec()+600000
		for guest in room.values(): close_peer(guest)
	elif room.has(0):
		room[0].send_text("left:"+str(p.id))
func register(s,text):
	var key=""
	var id=0
	if text=="FF4:host":
		key=allocate_code()
		if key.is_empty(): close_peer(s); return
		rooms[key]={}
	elif text=="FF3:host":
		key=rng.generate_random_bytes(16).hex_encode()
		rooms[key]={}
	elif text.begins_with("FF3:join:") or text.begins_with("FF4:join:"):
		key=text.substr(9)
		var now=Time.get_ticks_msec()
		while not failures.is_empty() and failures[0]<now-30000: failures.pop_front()
		var short_code=text.begins_with("FF4:")
		if short_code and failures.size()>=20: close_peer(s); return
		if key.length()!=(4 if short_code else 32) or not rooms.has(key) or rooms[key].size()>=4:
			if short_code: failures.append(now)
			close_peer(s); return
		id=1
		while rooms[key].has(id): id+=1
	else:
		close_peer(s); return
	rooms[key][id]=s
	peers[s].id=id; peers[s].key=key
	s.send_text("room:"+key if id==0 else "joined:"+str(id))
func poll():
	var now=Time.get_ticks_msec()
	for i in range(12):
		if not listener.is_connection_available(): break
		var stream=listener.take_connection()
		if peers.size()>=96: stream.disconnect_from_host(); continue
		stream.set_no_delay(true)
		var s=WebSocketPeer.new()
		s.inbound_buffer_size=131072; s.outbound_buffer_size=262144
		if s.accept_stream(stream)==OK:
			peers[s]={"key":"","id":-1,"end":now+15000,"window":now,"used":0}
	for s in peers.keys():
		if not peers.has(s): continue
		s.poll()
		var p=peers[s]
		if now>p.end or s.get_ready_state()==WebSocketPeer.STATE_CLOSED:
			close_peer(s); continue
		if now-p.window>=1000: p.window=now; p.used=0
		for i in range(mini(128,s.get_available_packet_count())):
			var data=s.get_packet()
			p.used+=data.size()+32
			if p.used>(1600000 if p.id==0 else 120000) or data.size()>1600:
				close_peer(s); break
			if p.id<0:
				if not s.was_string_packet() or data.size()>64: close_peer(s); break
				register(s,data.get_string_from_utf8())
				if not peers.has(s): break
				p.end=now+600000; continue
			if s.was_string_packet() or data.size()<3: close_peer(s); break
			var room=rooms[p.key]
			var dest=data[0] if p.id==0 else 0
			if dest==p.id or not room.has(dest): continue
			data[0]=p.id if p.id!=0 else dest
			var target=room[dest]
			if target.send(data)!=OK:
				close_peer(target); break
			p.end=now+600000; peers[target].end=now+600000
