extends SceneTree
# One opaque room key, one host, up to three guests. No match state or disk storage.
var listener=TCPServer.new()
var peers={}
var rooms={}
var rng=Crypto.new()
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
		for guest in room.values(): close_peer(guest)
	elif room.has(0):
		room[0].send_text("left:"+str(p.id))
func register(s,text):
	var key=""
	var id=0
	if text=="FF3:host":
		key=rng.generate_random_bytes(16).hex_encode()
		rooms[key]={}
	elif text.begins_with("FF3:join:"):
		key=text.substr(9)
		if not rooms.has(key) or rooms[key].size()>=4:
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
