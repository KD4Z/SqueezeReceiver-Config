# Prints request packets built by the ORIGINAL Net::UDAP, to compare with the port.
# usage: perl -I<v1.1>/src/Net-UDAP/lib reference.pl
use strict; use warnings; use Socket;
use Net::UDAP::MessageOut; use Net::UDAP::Constant; use Net::UDAP::Util;
my $mac = encode_mac('00:04:20:16:05:8f');
sub emit {
    my ($label, %a) = @_;
    print "$label ", unpack('H*', Net::UDAP::MessageOut->new({%a})->packed), "\n";
}
emit('discover', ucp_method => UCP_METHOD_ADV_DISCOVER, src_ip => inet_aton('192.168.1.5'));
emit('getip',    ucp_method => UCP_METHOD_GET_IP, dst_mac => $mac);
emit('reset',    ucp_method => UCP_METHOD_RESET,  dst_mac => $mac);
emit('getdata',  ucp_method => UCP_METHOD_GET_DATA, dst_mac => $mac,
     data_to_get => [ sort keys %$field_default_from_name ]);
my %v = (lan_ip_mode => 1, interface => 0, squeezecenter_address => '192.168.1.110',
         wireless_SSID => 'My Network', hostname => 'kitchen', wireless_wpa_psk => 'correct horse battery',
         wireless_wep_key_0 => '0123456789', wireless_wep_key_3 => '00112233445566778899aabbcc');
emit("set:$_=$v{$_}", ucp_method => UCP_METHOD_SET_DATA, dst_mac => $mac, data_to_set => { $_ => $v{$_} })
    for sort keys %v;
