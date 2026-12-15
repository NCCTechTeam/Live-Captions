import { InstanceBase, InstanceStatus, combineRgb } from '@companion-module/base'

/**
 * Companion module for the Live Captions Mac app.
 * Talks to the app's built-in control port (default 8766) over HTTP and polls its status
 * so buttons can light up and show live values.
 */

const RED = combineRgb(200, 0, 0)
const GREEN = combineRgb(0, 150, 0)
const AMBER = combineRgb(230, 140, 0)
const BLUE = combineRgb(0, 80, 160)
const GREY = combineRgb(60, 60, 60)
const BLACK = combineRgb(0, 0, 0)
const WHITE = combineRgb(255, 255, 255)

const EMPTY_STATE = {
	connected: false,
	live: false,
	playing: false,
	hidden: false,
	mode: 'idle',
	delay: 0,
	position: 0,
	duration: 0,
	timecode: '00:00:00',
	cue: 0,
	cueCount: 0,
	text: '',
	file: '',
}

export default class LiveCaptionsInstance extends InstanceBase {
	constructor(internal) {
		super(internal)
		this.state = { ...EMPTY_STATE }
		this.pollTimer = null
		this.polling = false
	}

	// MARK: Lifecycle

	async init(config) {
		this.config = config
		this.setActionDefinitions(this.actionDefinitions())
		this.setFeedbackDefinitions(this.feedbackDefinitions())
		this.setVariableDefinitions(this.variableDefinitions())
		this.setPresetDefinitions(...this.presetDefinitions())
		this.publishState()
		this.startPolling()
	}

	async destroy() {
		this.stopPolling()
	}

	async configUpdated(config) {
		this.config = config
		this.state = { ...EMPTY_STATE }
		this.publishState()
		this.startPolling()
	}

	getConfigFields() {
		return [
			{
				type: 'static-text',
				id: 'info',
				width: 12,
				label: 'Live Captions',
				value:
					'Enter the address of the Mac running Live Captions. It is shown in the app under Remote control. Use 127.0.0.1 if Companion runs on the same Mac.',
			},
			{
				type: 'textinput',
				id: 'host',
				label: 'Mac address',
				width: 8,
				default: '127.0.0.1',
			},
			{
				type: 'number',
				id: 'port',
				label: 'Port',
				width: 4,
				default: 8766,
				min: 1,
				max: 65535,
			},
		]
	}

	// MARK: Talking to the app

	baseUrl() {
		const host = String(this.config?.host || '127.0.0.1').trim()
		const port = Number(this.config?.port) || 8766
		return `http://${host}:${port}`
	}

	/** Sends one command (e.g. "/live/toggle") and updates state from the reply. */
	async send(path) {
		try {
			const response = await fetch(this.baseUrl() + path, { signal: AbortSignal.timeout(2500) })
			const body = await response.json()
			this.applyState(body, true)
			if (body && body.ok === false && body.error) this.log('warn', `Live Captions: ${body.error}`)
		} catch (error) {
			this.applyState(null, false)
			this.log('warn', `Couldn't reach Live Captions at ${this.baseUrl()}: ${error.message}`)
		}
	}

	startPolling() {
		this.stopPolling()
		this.updateStatus(InstanceStatus.Connecting)
		const tick = async () => {
			if (this.polling) return
			this.polling = true
			try {
				const response = await fetch(this.baseUrl() + '/status', { signal: AbortSignal.timeout(2000) })
				this.applyState(await response.json(), true)
			} catch {
				this.applyState(null, false)
			} finally {
				this.polling = false
			}
		}
		tick()
		this.pollTimer = setInterval(tick, 500)
	}

	stopPolling() {
		if (this.pollTimer) clearInterval(this.pollTimer)
		this.pollTimer = null
	}

	applyState(body, connected) {
		const wasConnected = this.state.connected
		if (connected && body) {
			this.state = {
				connected: true,
				live: !!body.live,
				playing: !!body.playing,
				hidden: !!body.hidden,
				mode: String(body.mode || 'idle'),
				delay: Number(body.delay) || 0,
				position: Number(body.position) || 0,
				duration: Number(body.duration) || 0,
				timecode: String(body.timecode || '00:00:00'),
				cue: Number(body.cue) || 0,
				cueCount: Number(body.cueCount) || 0,
				text: String(body.text || ''),
				file: String(body.file || ''),
			}
		} else {
			this.state = { ...EMPTY_STATE }
		}
		if (this.state.connected !== wasConnected) {
			this.updateStatus(
				this.state.connected ? InstanceStatus.Ok : InstanceStatus.ConnectionFailure,
				this.state.connected ? null : `Can't reach Live Captions at ${this.baseUrl()}`,
			)
		}
		this.publishState()
	}

	publishState() {
		const s = this.state
		const statusText = !s.connected
			? 'Offline'
			: s.mode === 'live'
				? 'Live'
				: s.mode === 'playing'
					? 'Playing'
					: s.mode === 'paused'
						? 'Paused'
						: 'Ready'
		this.setVariableValues({
			status: statusText,
			connected: s.connected ? 'Yes' : 'No',
			live: s.live ? 'Yes' : 'No',
			hidden: s.hidden ? 'Hidden' : 'Showing',
			delay: s.live ? `${s.delay.toFixed(1)} s` : '-',
			delay_seconds: s.live ? s.delay : 0,
			timecode: s.timecode,
			duration: formatTime(s.duration),
			caption_number: s.cue,
			caption_count: s.cueCount,
			caption_progress: s.cueCount ? `${s.cue} of ${s.cueCount}` : '-',
			caption_text: s.text,
			file: s.file || '-',
		})
		this.checkAllFeedbacks()
	}

	// MARK: Actions

	actionDefinitions() {
		const simple = (name, path, description) => ({
			name,
			description,
			options: [],
			callback: async () => this.send(path),
		})
		return {
			live_toggle: simple('Live captioning: Start / Stop', '/live/toggle', 'Starts captioning if stopped, stops it if running.'),
			live_start: simple('Live captioning: Start', '/live/start', 'Starts live captioning (begins a new SRT file).'),
			live_stop: simple('Live captioning: Stop', '/live/stop', 'Stops live captioning and saves the SRT file.'),

			output_hide: simple('Captions: Hide', '/hide', 'Hides captions on the output window.'),
			output_show: simple('Captions: Show', '/show', 'Shows captions on the output window.'),
			output_toggle: simple('Captions: Hide / Show', '/togglehide', 'Switches between hidden and showing.'),
			output_clear: simple('Captions: Clear screen', '/clear', 'Clears the captions currently on screen.'),

			play_toggle: simple('SRT playback: Play / Pause', '/toggle'),
			play: simple('SRT playback: Play', '/play'),
			pause: simple('SRT playback: Pause', '/pause'),
			stop: simple('SRT playback: Stop', '/stop', 'Stops playback and goes back to the start.'),
			restart: simple('SRT playback: Play from the top', '/restart'),
			next: simple('SRT playback: Next caption', '/next'),
			previous: simple('SRT playback: Previous caption', '/prev'),
			forward: {
				name: 'SRT playback: Skip forward',
				options: [{ type: 'number', id: 'seconds', label: 'Seconds', default: 5, min: 1, max: 600 }],
				callback: async (event) => this.send(`/forward/${Number(event.options.seconds) || 5}`),
			},
			back: {
				name: 'SRT playback: Skip back',
				options: [{ type: 'number', id: 'seconds', label: 'Seconds', default: 5, min: 1, max: 600 }],
				callback: async (event) => this.send(`/back/${Number(event.options.seconds) || 5}`),
			},
			seek: {
				name: 'SRT playback: Jump to time',
				options: [
					{
						type: 'textinput',
						id: 'time',
						label: 'Time (hours:minutes:seconds, e.g. 00:12:30)',
						default: '00:00:00',
					},
				],
				callback: async (event) =>
					this.send(`/seek?t=${encodeURIComponent(String(event.options.time || '0').trim())}`),
			},
			load: {
				name: 'SRT playback: Load an SRT file',
				description: 'Loads a caption file on the Live Captions Mac for playback.',
				options: [
					{
						type: 'textinput',
						id: 'path',
						label: 'File path on the Live Captions Mac (e.g. /Users/name/Documents/Live Captions/Sermon.srt)',
						default: '',
					},
				],
				callback: async (event) => {
					const path = String(event.options.path || '').trim()
					if (!path) return this.log('warn', 'Load an SRT file: no file path entered')
					return this.send(`/load?path=${encodeURIComponent(path)}`)
				},
			},
		}
	}

	// MARK: Feedbacks

	feedbackDefinitions() {
		const flag = (name, description, color, test) => ({
			type: 'boolean',
			name,
			description,
			defaultStyle: { bgcolor: color, color: WHITE },
			options: [],
			callback: () => test(this.state),
		})
		return {
			is_live: flag('Live captioning is running', 'Lights the button while captioning is live.', RED, (s) => s.live),
			is_hidden: flag('Captions are hidden', 'Lights the button while captions are hidden from the output.', AMBER, (s) => s.hidden),
			is_playing: flag('SRT is playing', 'Lights the button while an SRT file is playing back.', GREEN, (s) => s.playing),
			is_paused: flag('SRT is paused', 'Lights the button while SRT playback is paused.', BLUE, (s) => s.mode === 'paused'),
			is_offline: flag("Can't reach Live Captions", 'Lights the button when Companion loses contact with the app.', GREY, (s) => !s.connected),
			is_behind: {
				type: 'boolean',
				name: 'Captions are falling behind',
				description: 'Lights the button when live captions are more than the chosen number of seconds behind the speaker.',
				defaultStyle: { bgcolor: AMBER, color: BLACK },
				options: [{ type: 'number', id: 'seconds', label: 'Warn when more than (seconds)', default: 3, min: 1, max: 30 }],
				callback: (feedback) => this.state.live && this.state.delay > (Number(feedback.options.seconds) || 3),
			},
		}
	}

	// MARK: Variables

	variableDefinitions() {
		return {
			status: { name: 'Status (Live, Playing, Paused, Ready or Offline)' },
			connected: { name: 'Connected to Live Captions (Yes/No)' },
			live: { name: 'Live captioning running (Yes/No)' },
			hidden: { name: 'Captions hidden or showing' },
			delay: { name: 'Caption delay, e.g. "1.2 s"' },
			delay_seconds: { name: 'Caption delay in seconds (number)' },
			timecode: { name: 'SRT playback position' },
			duration: { name: 'SRT length' },
			caption_number: { name: 'Current caption number in SRT playback' },
			caption_count: { name: 'Number of captions in the loaded SRT' },
			caption_progress: { name: 'Caption progress, e.g. "45 of 468"' },
			caption_text: { name: 'Caption currently on screen' },
			file: { name: 'Loaded SRT file' },
		}
	}

	// MARK: Presets (ready-made buttons)

	presetDefinitions() {
		const v = (name) => `$(${this.label}:${name})`
		const button = (name, text, actionId, feedbacks = [], options = {}, bgcolor = BLACK, size = '14') => ({
			type: 'simple',
			name,
			style: { text, size, color: WHITE, bgcolor },
			steps: [{ down: [{ actionId, options }], up: [] }],
			feedbacks,
		})
		const display = (name, text, feedbacks = [], size = '14') => ({
			type: 'simple',
			name,
			style: { text, size, color: WHITE, bgcolor: BLACK },
			steps: [{ down: [], up: [] }],
			feedbacks,
		})
		const fbStyle = (feedbackId, style, options = {}) => ({ feedbackId, options, style })

		const presets = {
			live_toggle: button('Start / Stop Captioning', `CAPTIONS\\n${v('status')}`, 'live_toggle', [
				fbStyle('is_live', { bgcolor: RED, color: WHITE }),
				fbStyle('is_offline', { bgcolor: GREY, color: WHITE }),
			]),
			live_start: button('Start Captioning', 'START\\nCAPTIONS', 'live_start', [fbStyle('is_live', { bgcolor: RED, color: WHITE })]),
			live_stop: button('Stop Captioning', 'STOP\\nCAPTIONS', 'live_stop'),
			delay: display('Caption Delay', `DELAY\\n${v('delay')}`, [fbStyle('is_behind', { bgcolor: AMBER, color: BLACK }, { seconds: 3 })]),

			output_toggle: button('Hide / Show Captions', `CAPTIONS\\n${v('hidden')}`, 'output_toggle', [
				fbStyle('is_hidden', { bgcolor: AMBER, color: BLACK }),
			]),
			output_hide: button('Hide Captions', 'HIDE\\nCAPTIONS', 'output_hide', [fbStyle('is_hidden', { bgcolor: AMBER, color: BLACK })]),
			output_show: button('Show Captions', 'SHOW\\nCAPTIONS', 'output_show'),
			output_clear: button('Clear Screen', 'CLEAR\\nSCREEN', 'output_clear'),
			caption_text: display('Caption on Screen', v('caption_text'), [], '7'),

			play_toggle: button('Play / Pause', `PLAY /\\nPAUSE\\n${v('timecode')}`, 'play_toggle', [
				fbStyle('is_playing', { bgcolor: GREEN, color: WHITE }),
				fbStyle('is_paused', { bgcolor: BLUE, color: WHITE }),
			]),
			stop: button('Stop', 'STOP', 'stop'),
			restart: button('Play from the Top', 'FROM\\nTOP', 'restart'),
			previous: button('Previous Caption', 'PREV\\nCAPTION', 'previous'),
			next: button('Next Caption', 'NEXT\\nCAPTION', 'next'),
			back: button('Back 5 Seconds', 'BACK\\n5 SEC', 'back', [], { seconds: 5 }),
			forward: button('Forward 5 Seconds', 'FWD\\n5 SEC', 'forward', [], { seconds: 5 }),
			timecode: display('Playback Position', `${v('timecode')}\\n${v('caption_progress')}`),

			status: display('Connection Status', `LIVE CAPTIONS\\n${v('status')}`, [
				fbStyle('is_offline', { bgcolor: GREY, color: WHITE }),
			]),
		}

		const structure = [
			{
				id: 'live',
				name: 'Live captioning',
				description: 'Start and stop captioning the speaker.',
				definitions: ['live_toggle', 'live_start', 'live_stop', 'delay'],
			},
			{
				id: 'output',
				name: 'Captions on screen',
				description: 'Hide, show or clear what is on the caption output.',
				definitions: ['output_toggle', 'output_hide', 'output_show', 'output_clear', 'caption_text'],
			},
			{
				id: 'playback',
				name: 'SRT playback',
				description: 'Play back a loaded caption file.',
				definitions: ['play_toggle', 'stop', 'restart', 'previous', 'next', 'back', 'forward', 'timecode'],
			},
			{
				id: 'status',
				name: 'Status',
				definitions: ['status'],
			},
		]
		return [structure, presets]
	}
}

export const UpgradeScripts = []

function formatTime(seconds) {
	const total = Math.max(0, Math.floor(Number(seconds) || 0))
	const h = Math.floor(total / 3600)
	const m = Math.floor((total % 3600) / 60)
	const s = total % 60
	return [h, m, s].map((n) => String(n).padStart(2, '0')).join(':')
}
