require "awsm-ast"
require "awsm-wasm"

# Root namespace for the `awsm` pure-Crystal WebAssembly toolkit.
module Awsm
end

require "./awsm/debug/name_section"
require "./awsm/debug/dwarf_info"
require "./awsm/debug/symbolizer"
require "./awsm/debug/profiler"
