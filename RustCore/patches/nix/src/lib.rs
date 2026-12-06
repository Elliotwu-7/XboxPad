//! Minimal `nix 0.26` compatibility crate covering `nix::ifaddrs` and `nix::sys::socket`
//! used by `webrtc-util 0.17.2`, adding full HarmonyOS (`*-unknown-linux-ohos`) support
//! alongside macOS, iOS, and Linux.

pub mod sys {
    pub mod socket {
        use std::net::Ipv6Addr;

        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
        pub enum AddressFamily {
            Inet,
            Inet6,
            #[cfg(any(
                target_os = "android",
                target_os = "linux",
                target_os = "illumos",
                target_os = "fuchsia",
                target_os = "solaris"
            ))]
            Packet,
            #[cfg(any(
                target_os = "dragonfly",
                target_os = "freebsd",
                target_os = "ios",
                target_os = "macos",
                target_os = "illumos",
                target_os = "netbsd",
                target_os = "openbsd"
            ))]
            Link,
            Unspec,
        }

        #[derive(Debug, Clone, Copy)]
        pub struct SockaddrIn(libc::sockaddr_in);

        impl SockaddrIn {
            /// Returns host-byte-order IPv4 address matching `nix 0.26` `SockaddrIn::ip()`.
            pub fn ip(&self) -> u32 {
                u32::from_be(self.0.sin_addr.s_addr)
            }

            pub fn port(&self) -> u16 {
                u16::from_be(self.0.sin_port)
            }
        }

        #[derive(Debug, Clone, Copy)]
        pub struct SockaddrIn6(libc::sockaddr_in6);

        impl SockaddrIn6 {
            pub fn ip(&self) -> Ipv6Addr {
                Ipv6Addr::from(self.0.sin6_addr.s6_addr)
            }

            pub fn port(&self) -> u16 {
                u16::from_be(self.0.sin6_port)
            }

            pub fn flowinfo(&self) -> u32 {
                self.0.sin6_flowinfo
            }

            pub fn scope_id(&self) -> u32 {
                self.0.sin6_scope_id
            }
        }

        pub trait SockaddrLike {
            fn family(&self) -> Option<AddressFamily>;
        }

        #[derive(Debug, Clone, Copy)]
        pub enum SockaddrStorage {
            V4(SockaddrIn),
            V6(SockaddrIn6),
            #[cfg(any(
                target_os = "android",
                target_os = "linux",
                target_os = "illumos",
                target_os = "fuchsia",
                target_os = "solaris"
            ))]
            Packet,
            #[cfg(any(
                target_os = "dragonfly",
                target_os = "freebsd",
                target_os = "ios",
                target_os = "macos",
                target_os = "illumos",
                target_os = "netbsd",
                target_os = "openbsd"
            ))]
            Link,
            Other,
        }

        impl SockaddrStorage {
            pub(crate) unsafe fn from_raw(sa: *const libc::sockaddr) -> Option<Self> {
                if sa.is_null() {
                    return None;
                }
                let family = (*sa).sa_family as libc::c_int;
                if family == libc::AF_INET {
                    let sin = *(sa as *const libc::sockaddr_in);
                    return Some(Self::V4(SockaddrIn(sin)));
                }
                if family == libc::AF_INET6 {
                    let sin6 = *(sa as *const libc::sockaddr_in6);
                    return Some(Self::V6(SockaddrIn6(sin6)));
                }
                #[cfg(any(
                    target_os = "android",
                    target_os = "linux",
                    target_os = "illumos",
                    target_os = "fuchsia",
                    target_os = "solaris"
                ))]
                if family == libc::AF_PACKET {
                    return Some(Self::Packet);
                }
                #[cfg(any(
                    target_os = "dragonfly",
                    target_os = "freebsd",
                    target_os = "ios",
                    target_os = "macos",
                    target_os = "illumos",
                    target_os = "netbsd",
                    target_os = "openbsd"
                ))]
                if family == libc::AF_LINK {
                    return Some(Self::Link);
                }
                Some(Self::Other)
            }

            pub fn as_sockaddr_in(&self) -> Option<&SockaddrIn> {
                match self {
                    Self::V4(v4) => Some(v4),
                    _ => None,
                }
            }

            pub fn as_sockaddr_in6(&self) -> Option<&SockaddrIn6> {
                match self {
                    Self::V6(v6) => Some(v6),
                    _ => None,
                }
            }
        }

        impl SockaddrLike for SockaddrStorage {
            fn family(&self) -> Option<AddressFamily> {
                match self {
                    Self::V4(_) => Some(AddressFamily::Inet),
                    Self::V6(_) => Some(AddressFamily::Inet6),
                    #[cfg(any(
                        target_os = "android",
                        target_os = "linux",
                        target_os = "illumos",
                        target_os = "fuchsia",
                        target_os = "solaris"
                    ))]
                    Self::Packet => Some(AddressFamily::Packet),
                    #[cfg(any(
                        target_os = "dragonfly",
                        target_os = "freebsd",
                        target_os = "ios",
                        target_os = "macos",
                        target_os = "illumos",
                        target_os = "netbsd",
                        target_os = "openbsd"
                    ))]
                    Self::Link => Some(AddressFamily::Link),
                    Self::Other => Some(AddressFamily::Unspec),
                }
            }
        }
    }
}

pub mod ifaddrs {
    use std::ffi::CStr;
    use std::io;

    use crate::sys::socket::SockaddrStorage;

    #[derive(Debug, Clone)]
    pub struct InterfaceAddress {
        pub interface_name: String,
        pub address: Option<SockaddrStorage>,
        pub netmask: Option<SockaddrStorage>,
        pub broadcast: Option<SockaddrStorage>,
        pub destination: Option<SockaddrStorage>,
    }

    pub fn getifaddrs() -> io::Result<std::vec::IntoIter<InterfaceAddress>> {
        let mut addrs: *mut libc::ifaddrs = std::ptr::null_mut();
        let rc = unsafe { libc::getifaddrs(&mut addrs) };
        if rc != 0 {
            return Err(io::Error::last_os_error());
        }

        let mut list = Vec::new();
        let mut cursor = addrs;
        while !cursor.is_null() {
            let ifa = unsafe { &*cursor };
            let name = if ifa.ifa_name.is_null() {
                String::new()
            } else {
                unsafe { CStr::from_ptr(ifa.ifa_name) }
                    .to_string_lossy()
                    .into_owned()
            };

            let address = unsafe { SockaddrStorage::from_raw(ifa.ifa_addr) };
            let netmask = unsafe { SockaddrStorage::from_raw(ifa.ifa_netmask) };

            let flags = ifa.ifa_flags as i32;
            #[cfg(any(target_os = "linux", target_os = "android"))]
            let peer_ptr = ifa.ifa_ifu;
            #[cfg(not(any(target_os = "linux", target_os = "android")))]
            let peer_ptr = ifa.ifa_dstaddr;

            let destination = if (flags & libc::IFF_POINTOPOINT) != 0 {
                unsafe { SockaddrStorage::from_raw(peer_ptr) }
            } else {
                None
            };
            let broadcast = if (flags & libc::IFF_BROADCAST) != 0 {
                unsafe { SockaddrStorage::from_raw(peer_ptr) }
            } else {
                None
            };

            list.push(InterfaceAddress {
                interface_name: name,
                address,
                netmask,
                broadcast,
                destination,
            });
            cursor = ifa.ifa_next;
        }

        if !addrs.is_null() {
            unsafe { libc::freeifaddrs(addrs) };
        }
        Ok(list.into_iter())
    }
}
