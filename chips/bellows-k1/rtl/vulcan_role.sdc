# Only asynchronous reset assertions and the first stages of the DDR ownership
# synchronizers are excepted. DDR payload paths terminate in dual-clock RAMs.
set k1_reset_pins [get_pins -compatibility_mode -nocase -nowarn \
    {*bellows_k1_reset:*|release_pipe[*]|prn *bellows_k1_reset:*|release_pipe[*]|clrn}]
if {[get_collection_size $k1_reset_pins] > 0} {
    set_false_path -to $k1_reset_pins
}
foreach {src dst} {
    req_toggle req_sync
    ack_toggle ack_sync
    native_up up_sync
} {
    set k1_src [get_keepers -nowarn [format {*bellows_k1_ddr:*|%s} $src]]
    set k1_dst [get_keepers -nowarn [format {*bellows_k1_ddr:*|%s[0]} $dst]]
    if {[get_collection_size $k1_src] > 0 && [get_collection_size $k1_dst] > 0} {
        set_false_path -from $k1_src -to $k1_dst
    }
}
