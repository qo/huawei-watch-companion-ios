"""Read-only probe: LinkParams only (unencrypted, sent by every client before pairing; binds nothing)."""
import asyncio

from hwlink import open_session


async def main() -> None:
    s = await open_session(capture="probe")
    try:
        li = await s.link_params()
        print(f"protocol {li.protocol_version}, slice {li.slice_size}, mtu {li.mtu}, auth version {li.auth_version}, "
              f"support type {li.support_type}, auth algo {li.auth_algo}, bond state {li.bond_state}, "
              f"encrypt method {li.encrypt_method} ({'GCM' if li.uses_gcm else 'CBC'}), server nonce {len(li.server_nonce)}B")
    finally:
        await s.client.disconnect()


asyncio.run(main())
