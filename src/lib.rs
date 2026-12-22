#![recursion_limit = "256"]
//! Dashboard model and local worker adapters, independent of any desktop panel.
pub mod agents;
pub mod api;
pub mod config;
pub mod import;
mod jenkins;
pub mod limits;
mod mcp;
pub mod model;
pub mod preferences;
mod sources;
pub mod tokens;
