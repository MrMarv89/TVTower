SuperStrict

'=============================================================================
' State Checksum and Resync System for Multiplayer
'
' How it works:
'   - Server computes a checksum at every game-minute boundary and broadcasts it
'   - Clients compare the received checksum with their own local computation
'   - On mismatch, server sends a compact state snapshot to the affected client
'   - Client applies the snapshot to correct its local state
'
' Checksum covers: game time (as minute number) + money of all 4 players
' This catches the most common causes of desync (PRNG drift, missed events)
'=============================================================================

Import "game.world.worldtime.bmx"
Import "game.player.bmx"
Import "game.gameconstants.bmx"
Import "Dig/base.util.logger.bmx"
Import "basefunctions_network.bmx"


Type TStateChecksum

	'how many consecutive mismatches before forcing a full resync
	Const MISMATCH_THRESHOLD:Int = 2

	'track consecutive mismatches per client playerID
	Global _mismatchCount:Int[5]   '1-indexed, slots 1..4

	'track the last minute we sent/verified a checksum for (avoids double-processing)
	Global _lastChecksumMinute:Long = -1


	'-------------------------------------------------------------------------
	' Compute a deterministic checksum over the critical integer game state.
	' Returns a Long that should be identical on server and all clients if
	' their simulations are in sync.
	'-------------------------------------------------------------------------
	Function Compute:Long()
		'canonical time unit: total game minutes elapsed since epoch
		Local minuteNumber:Long = GetWorldTime().GetTimeGoneAsMinute()

		'mix in money for each of the 4 player slots
		'using FNV-1a style mixing keeps the result sensitive to all inputs
		Local hash:Long = minuteNumber ~ $CBF29CE484222325:Long

		For Local i:Int = 1 To 4
			Local player:TPlayer = GetPlayer(i)
			Local money:Long = 0
			If player Then money = player.GetMoney()

			'FNV prime for 64-bit
			hash = hash ~ money
			hash :* $100000001B3:Long
			'fold in player slot so identical money values from different
			'players still produce different contributions
			hash = hash ~ Long(i)
			hash :* $100000001B3:Long
		Next

		Return hash
	End Function


	'-------------------------------------------------------------------------
	' Returns the current game minute number (the "tick counter" for sync).
	'-------------------------------------------------------------------------
	Function CurrentMinute:Long()
		Return GetWorldTime().GetTimeGoneAsMinute()
	End Function


	'-------------------------------------------------------------------------
	' Called on the server at each game-minute event.
	' Returns True if this minute was not already processed.
	'-------------------------------------------------------------------------
	Function ShouldSendForMinute:Int(minute:Long)
		If minute <= _lastChecksumMinute Then Return False
		_lastChecksumMinute = minute
		Return True
	End Function


	'-------------------------------------------------------------------------
	' Record a checksum mismatch for a client.
	' Returns True when the mismatch count crosses the resync threshold.
	'-------------------------------------------------------------------------
	Function RecordMismatch:Int(playerID:Int)
		If playerID < 1 Or playerID > 4 Then Return False
		_mismatchCount[playerID] :+ 1
		If _mismatchCount[playerID] >= MISMATCH_THRESHOLD
			_mismatchCount[playerID] = 0
			Return True
		End If
		Return False
	End Function


	'-------------------------------------------------------------------------
	' Reset mismatch counter when client is back in sync.
	'-------------------------------------------------------------------------
	Function ClearMismatch(playerID:Int)
		If playerID >= 1 And playerID <= 4 Then _mismatchCount[playerID] = 0
	End Function


	'-------------------------------------------------------------------------
	' Build a compact state snapshot (money per player + game time).
	' The snapshot is intentionally minimal - just enough to resync the state
	' that the checksum covers.
	'-------------------------------------------------------------------------
	Function BuildSnapshot:TStateSnapshot()
		Local snap:TStateSnapshot = New TStateSnapshot
		snap.minuteNumber = CurrentMinute()
		snap.timeGone     = GetWorldTime()._timeGone
		For Local i:Int = 1 To 4
			Local player:TPlayer = GetPlayer(i)
			If player Then snap.playerMoney[i-1] = player.GetMoney()
		Next
		Return snap
	End Function


	'-------------------------------------------------------------------------
	' Apply a received snapshot to the local simulation.
	'-------------------------------------------------------------------------
	Function ApplySnapshot(snap:TStateSnapshot)
		If Not snap Then Return
		TLogger.Log("TStateChecksum", "Applying resync snapshot for minute " + snap.minuteNumber, LOG_NETWORK)
		For Local i:Int = 1 To 4
			Local player:TPlayer = GetPlayer(i)
			If player
				Local finance:TPlayerFinance = player.GetFinance()
				If finance
					Local delta:Long = snap.playerMoney[i-1] - finance.money
					If delta <> 0
						'direct field write to avoid triggering game accounting events
						finance.money = snap.playerMoney[i-1]
						TLogger.Log("TStateChecksum", "  player " + i + " money corrected by " + delta, LOG_NETWORK)
					End If
				End If
			End If
		Next
		'do not force-set timeGone here; time is already synced by NET_SENDGAMESTATE
	End Function

End Type


'=============================================================================
' Compact snapshot transferred from server to a desynced client
'=============================================================================
Type TStateSnapshot

	Field minuteNumber:Long
	Field timeGone:Long
	Field playerMoney:Long[4]   '0-indexed internally


	'Serialise to a TNetworkObject starting at slot offset
	Method WriteToNetworkObject(obj:TNetworkObject, offset:Int = 1)
		obj.setLong( offset,   minuteNumber )
		obj.setLong( offset+1, timeGone )
		For Local i:Int = 0 To 3
			obj.setLong( offset+2+i, playerMoney[i] )
		Next
	End Method


	'Deserialise from a TNetworkObject
	Function ReadFromNetworkObject:TStateSnapshot(obj:TNetworkObject, offset:Int = 1)
		Local snap:TStateSnapshot = New TStateSnapshot
		snap.minuteNumber    = obj.getLong( offset )
		snap.timeGone        = obj.getLong( offset+1 )
		For Local i:Int = 0 To 3
			snap.playerMoney[i] = obj.getLong( offset+2+i )
		Next
		Return snap
	End Function

End Type
