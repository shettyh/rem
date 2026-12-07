import { validateDeckIcon } from '../domain/deckIcon'

export interface EmojiEntry {
  emoji: string
  name: string
  keywords: string
}

export interface EmojiCategory {
  id: string
  label: string
  items: readonly EmojiEntry[]
}

const RECENTS_STORAGE_KEY = 'rem:recent-deck-emojis'
const MAX_RECENTS = 16

export const EMOJI_CATEGORIES: readonly EmojiCategory[] = [
  {
    id: 'objects-study',
    label: 'Objects & Study',
    items: [
      { emoji: '📚', name: 'Books', keywords: 'books study reading library stack' },
      { emoji: '📖', name: 'Open Book', keywords: 'book open read literature' },
      { emoji: '📓', name: 'Notebook', keywords: 'notebook journal notes' },
      { emoji: '📝', name: 'Memo', keywords: 'memo note write pencil draft' },
      { emoji: '✏️', name: 'Pencil', keywords: 'pencil draw write edit' },
      { emoji: '🖋️', name: 'Fountain Pen', keywords: 'pen fountain write ink' },
      { emoji: '🧠', name: 'Brain', keywords: 'brain memory mind psychology neuroscience' },
      { emoji: '💡', name: 'Light Bulb', keywords: 'bulb idea light insight concept' },
      { emoji: '🔬', name: 'Microscope', keywords: 'microscope science biology lab research' },
      { emoji: '🧬', name: 'DNA', keywords: 'dna genetics biology molecular genome' },
      { emoji: '⚗️', name: 'Alembic', keywords: 'alembic chemistry lab science' },
      { emoji: '🧪', name: 'Test Tube', keywords: 'test tube chemistry experiment lab' },
      { emoji: '🔭', name: 'Telescope', keywords: 'telescope astronomy space stars physics' },
      { emoji: '📐', name: 'Triangular Ruler', keywords: 'ruler geometry math architecture' },
      { emoji: '🧮', name: 'Abacus', keywords: 'abacus math calculate arithmetic' },
      { emoji: '💻', name: 'Laptop', keywords: 'laptop code computer programming software cs' },
      { emoji: '🖥️', name: 'Desktop Computer', keywords: 'desktop computer monitor systems' },
      { emoji: '⌨️', name: 'Keyboard', keywords: 'keyboard typing code shortcuts' },
      { emoji: '⚙️', name: 'Gear', keywords: 'gear settings systems engineering rust' },
      { emoji: '🔧', name: 'Wrench', keywords: 'wrench tool build fix engineering' },
      { emoji: '🩺', name: 'Stethoscope', keywords: 'stethoscope medicine medical doctor anatomy clinical' },
      { emoji: '💊', name: 'Pill', keywords: 'pill pharmacology medicine pharmacy drugs' },
      { emoji: '🦴', name: 'Bone', keywords: 'bone anatomy skeleton orthopedics' },
      { emoji: '⚖️', name: 'Balance Scale', keywords: 'scales law justice legal ethics' },
      { emoji: '🏛️', name: 'Classical Building', keywords: 'history architecture classics civics museum' },
      { emoji: '🎨', name: 'Artist Palette', keywords: 'palette art design paint color' },
      { emoji: '🎵', name: 'Musical Note', keywords: 'music note theory audio' },
      { emoji: '🎹', name: 'Musical Keyboard', keywords: 'piano music keys chords' },
      { emoji: '🎸', name: 'Guitar', keywords: 'guitar music instrument' },
      { emoji: '🎬', name: 'Clapper Board', keywords: 'film cinema movie media' },
      { emoji: '📷', name: 'Camera', keywords: 'camera photography photo lens' },
      { emoji: '🎙️', name: 'Studio Microphone', keywords: 'microphone audio speaking podcast' },
      { emoji: '📊', name: 'Bar Chart', keywords: 'chart stats data analytics sql' },
      { emoji: '📈', name: 'Chart Increasing', keywords: 'finance economics stocks growth' },
      { emoji: '🔑', name: 'Key', keywords: 'key security cryptography auth' },
      { emoji: '🧩', name: 'Puzzle Piece', keywords: 'puzzle logic algorithms problem' },
    ],
  },
  {
    id: 'animals-nature',
    label: 'Animals & Nature',
    items: [
      { emoji: '🦀', name: 'Crab', keywords: 'crab rust ferris sea animal' },
      { emoji: '🐍', name: 'Snake', keywords: 'snake python reptile code' },
      { emoji: '🐳', name: 'Spouting Whale', keywords: 'whale docker ocean animal' },
      { emoji: '🦊', name: 'Fox', keywords: 'fox animal clever' },
      { emoji: '🦉', name: 'Owl', keywords: 'owl wisdom bird night' },
      { emoji: '🐝', name: 'Honeybee', keywords: 'bee insect nature honey' },
      { emoji: '🦋', name: 'Butterfly', keywords: 'butterfly insect nature' },
      { emoji: '🐙', name: 'Octopus', keywords: 'octopus sea marine' },
      { emoji: '🐢', name: 'Turtle', keywords: 'turtle slow steady' },
      { emoji: '🐬', name: 'Dolphin', keywords: 'dolphin sea ocean' },
      { emoji: '🦅', name: 'Eagle', keywords: 'eagle bird sky' },
      { emoji: '🦁', name: 'Lion', keywords: 'lion animal' },
      { emoji: '🐻', name: 'Bear', keywords: 'bear animal forest' },
      { emoji: '🐱', name: 'Cat Face', keywords: 'cat pet animal' },
      { emoji: '🐶', name: 'Dog Face', keywords: 'dog pet animal' },
      { emoji: '🐸', name: 'Frog', keywords: 'frog amphibian' },
      { emoji: '🌱', name: 'Seedling', keywords: 'seedling plant grow botany beginner' },
      { emoji: '🌿', name: 'Herb', keywords: 'herb leaf botany plant nature' },
      { emoji: '🌳', name: 'Deciduous Tree', keywords: 'tree forest nature data structure' },
      { emoji: '🌲', name: 'Evergreen Tree', keywords: 'evergreen pine tree forest' },
      { emoji: '🌸', name: 'Cherry Blossom', keywords: 'cherry blossom sakura flower japan' },
      { emoji: '🌻', name: 'Sunflower', keywords: 'sunflower flower plant' },
      { emoji: '🍄', name: 'Mushroom', keywords: 'mushroom fungi mycology' },
      { emoji: '🌍', name: 'Globe Europe-Africa', keywords: 'earth globe world geography' },
      { emoji: '🌎', name: 'Globe Americas', keywords: 'earth globe world geography americas' },
      { emoji: '🌏', name: 'Globe Asia-Australia', keywords: 'earth globe world geography asia' },
      { emoji: '🌙', name: 'Crescent Moon', keywords: 'moon night sleep astronomy' },
      { emoji: '☀️', name: 'Sun', keywords: 'sun light morning astronomy' },
      { emoji: '⭐', name: 'Star', keywords: 'star favorite highlight' },
      { emoji: '🔥', name: 'Fire', keywords: 'fire flame streak hot' },
      { emoji: '🌊', name: 'Water Wave', keywords: 'wave ocean water physics' },
      { emoji: '🏔️', name: 'Snow-Capped Mountain', keywords: 'mountain geography geology peak' },
    ],
  },
  {
    id: 'languages-places',
    label: 'Languages & Places',
    items: [
      { emoji: '🇯🇵', name: 'Japan Flag', keywords: 'japan japanese kanji kana jlpt language' },
      { emoji: '🇪🇸', name: 'Spain Flag', keywords: 'spain spanish espanol language' },
      { emoji: '🇫🇷', name: 'France Flag', keywords: 'france french francais language' },
      { emoji: '🇩🇪', name: 'Germany Flag', keywords: 'germany german deutsch language' },
      { emoji: '🇮🇹', name: 'Italy Flag', keywords: 'italy italian italiano language' },
      { emoji: '🇰🇷', name: 'South Korea Flag', keywords: 'korea korean hangul language' },
      { emoji: '🇨🇳', name: 'China Flag', keywords: 'china chinese mandarin hanzi language' },
      { emoji: '🇹🇼', name: 'Taiwan Flag', keywords: 'taiwan chinese traditional mandarin language' },
      { emoji: '🇧🇷', name: 'Brazil Flag', keywords: 'brazil portuguese language' },
      { emoji: '🇵🇹', name: 'Portugal Flag', keywords: 'portugal portuguese language' },
      { emoji: '🇬🇧', name: 'United Kingdom Flag', keywords: 'uk english british language' },
      { emoji: '🇺🇸', name: 'United States Flag', keywords: 'us usa english american language' },
      { emoji: '🇮🇳', name: 'India Flag', keywords: 'india hindi sanskrit language' },
      { emoji: '🇷🇺', name: 'Russia Flag', keywords: 'russia russian cyrillic language' },
      { emoji: '🇸🇦', name: 'Saudi Arabia Flag', keywords: 'arabic language saudi' },
      { emoji: '🇬🇷', name: 'Greece Flag', keywords: 'greece greek classics language' },
      { emoji: '🇹🇷', name: 'Turkey Flag', keywords: 'turkey turkish language' },
      { emoji: '🇳🇱', name: 'Netherlands Flag', keywords: 'netherlands dutch language' },
      { emoji: '🇸🇪', name: 'Sweden Flag', keywords: 'sweden swedish language' },
      { emoji: '🇵🇱', name: 'Poland Flag', keywords: 'poland polish language' },
      { emoji: '🇻🇳', name: 'Vietnam Flag', keywords: 'vietnam vietnamese language' },
      { emoji: '🇹🇭', name: 'Thailand Flag', keywords: 'thailand thai language' },
      { emoji: '🇲🇽', name: 'Mexico Flag', keywords: 'mexico spanish language' },
      { emoji: '🗺️', name: 'World Map', keywords: 'map geography travel atlas' },
      { emoji: '🧭', name: 'Compass', keywords: 'compass navigation direction' },
      { emoji: '✈️', name: 'Airplane', keywords: 'airplane travel flight' },
      { emoji: '🚀', name: 'Rocket', keywords: 'rocket launch space aerospace' },
      { emoji: '⛩️', name: 'Shinto Shrine', keywords: 'torii shrine japan culture' },
      { emoji: '🗼', name: 'Tokyo Tower', keywords: 'tokyo japan tower' },
      { emoji: '🗽', name: 'Statue of Liberty', keywords: 'liberty nyc usa history' },
      { emoji: '🏰', name: 'Castle', keywords: 'castle medieval history europe' },
      { emoji: '🌐', name: 'Globe With Meridians', keywords: 'web network internet language global' },
    ],
  },
  {
    id: 'symbols-colors',
    label: 'Symbols & Colors',
    items: [
      { emoji: '⚡', name: 'High Voltage', keywords: 'lightning bolt fast energy electricity' },
      { emoji: '✨', name: 'Sparkles', keywords: 'sparkles magic clean polish' },
      { emoji: '🎯', name: 'Bullseye', keywords: 'target goal focus exam' },
      { emoji: '🏆', name: 'Trophy', keywords: 'trophy win mastery award' },
      { emoji: '💎', name: 'Gem Stone', keywords: 'gem ruby diamond crystal' },
      { emoji: '❤️', name: 'Red Heart', keywords: 'heart red love cardiology anatomy' },
      { emoji: '🧡', name: 'Orange Heart', keywords: 'heart orange' },
      { emoji: '💛', name: 'Yellow Heart', keywords: 'heart yellow' },
      { emoji: '💚', name: 'Green Heart', keywords: 'heart green' },
      { emoji: '💙', name: 'Blue Heart', keywords: 'heart blue' },
      { emoji: '💜', name: 'Purple Heart', keywords: 'heart purple' },
      { emoji: '🖤', name: 'Black Heart', keywords: 'heart black' },
      { emoji: '🤍', name: 'White Heart', keywords: 'heart white' },
      { emoji: '⚛️', name: 'Atom Symbol', keywords: 'atom physics quantum react science' },
      { emoji: '♾️', name: 'Infinity', keywords: 'infinity math calculus loop' },
      { emoji: '☯️', name: 'Yin Yang', keywords: 'yin yang philosophy balance' },
      { emoji: '♻️', name: 'Recycling Symbol', keywords: 'recycle loop cycle spaced repetition' },
      { emoji: '✅', name: 'Check Mark Button', keywords: 'check done complete verified' },
      { emoji: '🔖', name: 'Bookmark', keywords: 'bookmark reference save' },
      { emoji: '🏷️', name: 'Label', keywords: 'tag label metadata' },
      { emoji: '📌', name: 'Pushpin', keywords: 'pin important note' },
      { emoji: '🚩', name: 'Triangular Flag', keywords: 'flag milestone mark' },
      { emoji: '🔴', name: 'Red Circle', keywords: 'red circle dot color' },
      { emoji: '🟠', name: 'Orange Circle', keywords: 'orange circle dot color' },
      { emoji: '🟡', name: 'Yellow Circle', keywords: 'yellow circle dot color' },
      { emoji: '🟢', name: 'Green Circle', keywords: 'green circle dot color' },
      { emoji: '🔵', name: 'Blue Circle', keywords: 'blue circle dot color' },
      { emoji: '🟣', name: 'Purple Circle', keywords: 'purple circle dot color' },
    ],
  },
  {
    id: 'smileys-people',
    label: 'Smileys & People',
    items: [
      { emoji: '😀', name: 'Grinning Face', keywords: 'smile grin happy face' },
      { emoji: '😊', name: 'Smiling Face', keywords: 'smile blush warm happy' },
      { emoji: '😎', name: 'Smiling Face With Sunglasses', keywords: 'cool sunglasses face' },
      { emoji: '🤔', name: 'Thinking Face', keywords: 'thinking question philosophy' },
      { emoji: '🤓', name: 'Nerd Face', keywords: 'nerd geek study glasses' },
      { emoji: '🧐', name: 'Face With Monocle', keywords: 'monocle inspect study detail' },
      { emoji: '🥳', name: 'Partying Face', keywords: 'party celebrate fun' },
      { emoji: '🤯', name: 'Exploding Head', keywords: 'mind blown insight surprise' },
      { emoji: '😴', name: 'Sleeping Face', keywords: 'sleep rest dream' },
      { emoji: '👩‍💻', name: 'Technologist', keywords: 'developer coder programmer computer' },
      { emoji: '👨‍🔬', name: 'Scientist', keywords: 'scientist researcher lab' },
      { emoji: '👩‍⚕️', name: 'Health Worker', keywords: 'doctor nurse medicine medical' },
      { emoji: '👩‍🏫', name: 'Teacher', keywords: 'teacher school lecture learn' },
      { emoji: '🎓', name: 'Graduation Cap', keywords: 'graduation degree university exam school' },
      { emoji: '✍️', name: 'Writing Hand', keywords: 'writing essay kanji handwriting' },
      { emoji: '💪', name: 'Flexed Biceps', keywords: 'strength muscle fitness anatomy' },
      { emoji: '🧘', name: 'Person in Lotus Position', keywords: 'meditate calm focus yoga' },
      { emoji: '🏃', name: 'Person Running', keywords: 'run sport cardio' },
      { emoji: '👀', name: 'Eyes', keywords: 'eyes look review watch' },
      { emoji: '🗣️', name: 'Speaking Head', keywords: 'speaking pronunciation language speech' },
      { emoji: '👏', name: 'Clapping Hands', keywords: 'clap applause' },
      { emoji: '👍', name: 'Thumbs Up', keywords: 'thumbs up good ok' },
      { emoji: '🙌', name: 'Raising Hands', keywords: 'celebrate hands yay' },
      { emoji: '🤝', name: 'Handshake', keywords: 'handshake deal agreement' },
    ],
  },
]

const ALL_ENTRIES: readonly EmojiEntry[] = EMOJI_CATEGORIES.flatMap((c) => c.items)
const ENTRY_BY_EMOJI = new Map(ALL_ENTRIES.map((entry) => [entry.emoji, entry]))

export function searchEmojiCatalog(query: string): EmojiEntry[] {
  const tokens = query.trim().toLowerCase().split(/\s+/).filter(Boolean)
  if (tokens.length === 0) return []
  return ALL_ENTRIES.filter((entry) => {
    const hay = `${entry.name.toLowerCase()} ${entry.keywords}`
    return tokens.every((tok) => hay.includes(tok))
  })
}

export function emojiEntryFor(emoji: string): EmojiEntry {
  return ENTRY_BY_EMOJI.get(emoji) ?? { emoji, name: emoji, keywords: '' }
}

export function loadRecentEmojis(): string[] {
  try {
    const raw = localStorage.getItem(RECENTS_STORAGE_KEY)
    if (!raw) return []
    const parsed: unknown = JSON.parse(raw)
    if (!Array.isArray(parsed)) return []
    const seen = new Set<string>()
    const out: string[] = []
    for (const item of parsed) {
      if (typeof item !== 'string') continue
      try {
        const valid = validateDeckIcon(item)
        if (!seen.has(valid)) {
          seen.add(valid)
          out.push(valid)
          if (out.length >= MAX_RECENTS) break
        }
      } catch {
        continue
      }
    }
    return out
  } catch {
    return []
  }
}

export function recordRecentEmoji(emoji: string): string[] {
  const valid = validateDeckIcon(emoji)
  const next = [valid, ...loadRecentEmojis().filter((item) => item !== valid)].slice(0, MAX_RECENTS)
  try {
    localStorage.setItem(RECENTS_STORAGE_KEY, JSON.stringify(next))
  } catch {
    // Ignore storage quota/unavailable errors.
  }
  return next
}
