use flutter_rust_bridge::frb;
use serde::Serialize;
use std::path::Path;

use chardetng::EncodingDetector;
use encoding_rs::{Encoding, GB18030, WINDOWS_1252};
// Lofty 相关的导入
use lofty::config::{ParseOptions, ParsingMode, WriteOptions};
use lofty::file::{TaggedFile, TaggedFileExt};
use lofty::prelude::*;
use lofty::probe::Probe;
use lofty::tag::{Accessor, ItemKey, Tag, TagType};

#[derive(Default, Debug)]
#[frb(non_opaque)]
pub struct AudioInfoOptions {
    pub need_cover: bool,
    pub need_lyrics: bool,
    pub need_audio_props: bool,
    pub need_extra_tags: bool, // 包含:专辑艺术家、流派、年份
    pub need_track_number: bool,
}

#[derive(Debug, Serialize)]
#[frb(non_opaque)]
pub struct AudioInfo {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub cover: Option<Vec<u8>>,
    pub lyrics: Option<String>,
    pub duration_ms: Option<u64>,
    pub bitrate: Option<u32>,
    pub sample_rate: Option<u32>,
    pub year: Option<u32>,
    pub genre: Option<String>,
    pub album_artist: Option<String>,
    pub track_number: Option<u32>,
}

fn build_parse_options(options: &AudioInfoOptions, mode: ParsingMode) -> ParseOptions {
    ParseOptions::new()
        .parsing_mode(mode)
        .read_tags(true)
        .read_cover_art(options.need_cover)
        .read_properties(options.need_audio_props)
}

fn read_tagged_file(path: &Path, options: &AudioInfoOptions) -> Result<TaggedFile, String> {
    // 直接使用 Relaxed 模式单次解析，兼容非标准帧并避免对无封面/无主标签文件重复解析两遍
    Probe::open(path)
        .map_err(|e| e.to_string())?
        .options(build_parse_options(options, ParsingMode::Relaxed))
        .read()
        .map_err(|e| e.to_string())
}

// 标签读取优先级：主标签优先，其次现代 UTF-8/Unicode 标签（ID3v2 / Vorbis / MP4 / APE）
fn tag_read_priority(primary: TagType, tag_type: TagType) -> u8 {
    if tag_type == primary {
        return 0;
    }
    match tag_type {
        TagType::Id3v2 => 1,
        TagType::VorbisComments => 2,
        TagType::Mp4Ilst => 3,
        TagType::Ape => 4,
        TagType::RiffInfo => 5,
        TagType::AiffText => 6,
        TagType::Id3v1 => 7,
        _ => 8,
    }
}

fn ordered_tags(tagged_file: &TaggedFile) -> Vec<&Tag> {
    let primary = tagged_file.primary_tag_type();
    let mut tags: Vec<&Tag> = tagged_file.tags().iter().collect();
    tags.sort_by_key(|t| tag_read_priority(primary, t.tag_type()));
    tags
}

// ---- 老旧标签编码修复 ----

fn is_latin1_mojibake_candidate(s: &str) -> bool {
    let mut has_high = false;
    for ch in s.chars() {
        let code = ch as u32;
        if code > 0xFF {
            return false;
        }
        if code >= 0x80 {
            has_high = true;
        }
    }
    has_high
}

fn latin1_str_to_raw_bytes(s: &str) -> Vec<u8> {
    s.chars().map(|c| c as u8).collect()
}

fn has_adjacent_high_bytes(bytes: &[u8]) -> bool {
    bytes.windows(2).any(|w| w[0] >= 0xA1 && w[1] >= 0xA1)
}

fn is_cjk_like_char(c: char) -> bool {
    matches!(
        c as u32,
        0x3000..=0x303F
            | 0x3040..=0x30FF
            | 0x3400..=0x4DBF
            | 0x4E00..=0x9FFF
            | 0xAC00..=0xD7AF
            | 0xF900..=0xFAFF
            | 0xFF00..=0xFFEF
    )
}

fn contains_cjk_or_kana_or_hangul(s: &str) -> bool {
    s.chars().any(is_cjk_like_char)
}

fn all_non_ascii_are_cjk(s: &str) -> bool {
    let mut has_cjk = false;
    for c in s.chars() {
        if !c.is_ascii() {
            if !is_cjk_like_char(c) {
                return false;
            }
            has_cjk = true;
        }
    }
    has_cjk
}

fn is_cjk_encoding(enc: &'static Encoding) -> bool {
    enc == GB18030
        || enc == encoding_rs::GBK
        || enc == encoding_rs::BIG5
        || enc == encoding_rs::SHIFT_JIS
        || enc == encoding_rs::EUC_JP
        || enc == encoding_rs::EUC_KR
}

fn detect_tag_legacy_encoding(tag: &Tag) -> Option<&'static Encoding> {
    if !matches!(
        tag.tag_type(),
        TagType::Id3v1 | TagType::Id3v2 | TagType::RiffInfo | TagType::AiffText
    ) {
        return None;
    }

    let mut combined = Vec::new();
    for text in [
        tag.title(),
        tag.artist(),
        tag.album(),
        tag.genre(),
        tag.comment(),
    ]
    .into_iter()
    .flatten()
    {
        if is_latin1_mojibake_candidate(text.as_ref()) {
            if !combined.is_empty() {
                combined.push(b' ');
            }
            combined.extend_from_slice(&latin1_str_to_raw_bytes(text.as_ref()));
        }
    }
    for key in [ItemKey::AlbumArtist, ItemKey::Lyrics, ItemKey::UnsyncLyrics] {
        if let Some(text) = tag.get_string(key) {
            if is_latin1_mojibake_candidate(text) {
                if !combined.is_empty() {
                    combined.push(b' ');
                }
                combined.extend_from_slice(&latin1_str_to_raw_bytes(text));
            }
        }
    }

    if combined.is_empty() {
        return None;
    }

    if std::str::from_utf8(&combined).is_ok() {
        return Some(encoding_rs::UTF_8);
    }

    let mut detector = EncodingDetector::new();
    detector.feed(&combined, true);
    let guessed = detector.guess(None, true);

    if is_cjk_encoding(guessed) {
        let (decoded, had_errors) = guessed.decode_without_bom_handling(&combined);
        if !had_errors && contains_cjk_or_kana_or_hangul(&decoded) {
            return Some(guessed);
        }
    }

    if has_adjacent_high_bytes(&combined) {
        let (decoded, had_errors) = GB18030.decode_without_bom_handling(&combined);
        if !had_errors && all_non_ascii_are_cjk(&decoded) {
            return Some(GB18030);
        }
    }

    if combined.len() >= 12 && guessed != WINDOWS_1252 && guessed != encoding_rs::UTF_8 {
        let (_, had_errors) = guessed.decode_without_bom_handling(&combined);
        if !had_errors {
            return Some(guessed);
        }
    }

    None
}

fn repair_text_with_encoding(raw_str: &str, legacy_encoding: Option<&'static Encoding>) -> String {
    if !is_latin1_mojibake_candidate(raw_str) {
        return raw_str.to_string();
    }

    let raw_bytes = latin1_str_to_raw_bytes(raw_str);
    if let Ok(utf8) = std::str::from_utf8(&raw_bytes) {
        return utf8.to_string();
    }

    if let Some(enc) = legacy_encoding {
        let (decoded, had_errors) = enc.decode_without_bom_handling(&raw_bytes);
        if !had_errors {
            return decoded.into_owned();
        }
    }

    raw_str.to_string()
}

fn non_blank_repaired(
    value: Option<&str>,
    legacy_encoding: Option<&'static Encoding>,
) -> Option<String> {
    let raw = value?;
    if raw.trim().is_empty() {
        return None;
    }
    let repaired = repair_text_with_encoding(raw, legacy_encoding);
    if repaired.trim().is_empty() {
        None
    } else {
        Some(repaired)
    }
}

fn parse_year_from_tag(tag: &Tag) -> Option<u32> {
    let raw = tag
        .get_string(ItemKey::Year)
        .or_else(|| tag.get_string(ItemKey::RecordingDate))
        .or_else(|| tag.get_string(ItemKey::ReleaseDate))?;
    let trimmed = raw.trim();
    if trimmed.len() >= 4 {
        if let Ok(y) = trimmed[..4].parse::<u32>() {
            if (1000..=9999).contains(&y) {
                return Some(y);
            }
        }
    }
    trimmed.parse::<u32>().ok()
}

// 对Dart暴露的主函数

#[frb]
pub fn read_audio_info(path: String, options: AudioInfoOptions) -> Result<AudioInfo, String> {
    let path_ref = Path::new(&path);

    let tagged_file = read_tagged_file(path_ref, &options)?;

    let mut info = AudioInfo {
        title: None,
        artist: None,
        album: None,
        cover: None,
        lyrics: None,
        duration_ms: None,
        bitrate: None,
        sample_rate: None,
        year: None,
        genre: None,
        album_artist: None,
        track_number: None,
    };

    // 按优先级遍历所有标签并做字段级互补回退
    for tag in ordered_tags(&tagged_file) {
        let legacy_enc = detect_tag_legacy_encoding(tag);

        if info.title.is_none() {
            info.title = non_blank_repaired(tag.title().as_deref(), legacy_enc);
        }
        if info.artist.is_none() {
            info.artist = non_blank_repaired(tag.artist().as_deref(), legacy_enc);
        }
        if info.album.is_none() {
            info.album = non_blank_repaired(tag.album().as_deref(), legacy_enc);
        }

        if options.need_cover && info.cover.is_none() {
            if let Some(pic) = tag
                .pictures()
                .iter()
                .find(|p| {
                    p.pic_type() == lofty::picture::PictureType::CoverFront && !p.data().is_empty()
                })
                .or_else(|| tag.pictures().iter().find(|p| !p.data().is_empty()))
            {
                info.cover = Some(pic.data().to_vec());
            }
        }

        if options.need_lyrics && info.lyrics.is_none() {
            let raw = tag
                .get_string(ItemKey::Lyrics)
                .or_else(|| tag.get_string(ItemKey::UnsyncLyrics));
            info.lyrics = non_blank_repaired(raw, legacy_enc);
        }

        if options.need_extra_tags {
            if info.year.is_none() {
                info.year = parse_year_from_tag(tag);
            }
            if info.genre.is_none() {
                info.genre = non_blank_repaired(tag.genre().as_deref(), legacy_enc);
            }
            if info.album_artist.is_none() {
                info.album_artist =
                    non_blank_repaired(tag.get_string(ItemKey::AlbumArtist), legacy_enc);
            }
        }

        if options.need_track_number && info.track_number.is_none() {
            info.track_number = tag.track().or_else(|| {
                tag.get_string(ItemKey::TrackNumber)
                    .and_then(|s| s.split('/').next()?.trim().parse::<u32>().ok())
            });
        }
    }

    // 只在需要时读取音频属性，避免未使用警告
    if options.need_audio_props {
        let props = tagged_file.properties();

        info.duration_ms = Some(props.duration().as_millis() as u64);
        info.sample_rate = props.sample_rate();
        // 优先用音频码率，没的话用整体码率
        info.bitrate = props.audio_bitrate().or(props.overall_bitrate());
    }

    Ok(info)
}

#[frb]
pub fn write_replay_gain_tags(path: String, gain_db: f64, peak: f64) -> Result<(), String> {
    let mut tagged_file = Probe::open(&path)
        .map_err(|e| e.to_string())?
        .read()
        .map_err(|e| e.to_string())?;

    if tagged_file.primary_tag().is_none() {
        let mut tag = Tag::new(tagged_file.primary_tag_type());
        // 若文件仅有 APEv2 / ID3v1，先将可读基础字段复制到新建主标签，避免覆盖后遮蔽原标签信息
        for src in ordered_tags(&tagged_file).into_iter().rev() {
            let legacy_enc = detect_tag_legacy_encoding(src);
            if let Some(v) = non_blank_repaired(src.title().as_deref(), legacy_enc) {
                tag.set_title(v);
            }
            if let Some(v) = non_blank_repaired(src.artist().as_deref(), legacy_enc) {
                tag.set_artist(v);
            }
            if let Some(v) = non_blank_repaired(src.album().as_deref(), legacy_enc) {
                tag.set_album(v);
            }
            if let Some(v) = non_blank_repaired(src.get_string(ItemKey::AlbumArtist), legacy_enc) {
                tag.insert_text(ItemKey::AlbumArtist, v);
            }
            if let Some(v) = non_blank_repaired(src.genre().as_deref(), legacy_enc) {
                tag.set_genre(v);
            }
            if let Some(v) = src.track() {
                tag.set_track(v);
            }
            if !src.pictures().is_empty() {
                while !tag.pictures().is_empty() {
                    tag.remove_picture(0);
                }
                for pic in src.pictures() {
                    tag.push_picture(pic.clone());
                }
            }
        }
        tagged_file.insert_tag(tag);
    }

    let tag = tagged_file
        .primary_tag_mut()
        .ok_or_else(|| "无法创建或读取主标签".to_string())?;

    tag.insert_text(ItemKey::ReplayGainTrackGain, format!("{:.2} dB", gain_db));
    tag.insert_text(ItemKey::ReplayGainTrackPeak, format!("{:.6}", peak));

    tagged_file
        .save_to_path(&path, WriteOptions::default())
        .map_err(|e| e.to_string())
}
